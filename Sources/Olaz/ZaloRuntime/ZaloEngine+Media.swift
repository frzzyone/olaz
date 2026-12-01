import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the official client's media loader made of a message's photo / video thumbnail / video.
enum MediaResolution: Equatable, Sendable {
    /// A local file (the official `ZaloDownloads` copy) to load.
    case file(URL)
    /// Every source is gone and the message is past the official shelf life (Zalo shows "expired").
    case expired
    /// Could not be loaded now (offline, server error, not synced…); worth a retry.
    case unavailable
    /// This kind of media is not resolved through the official image loader.
    case unsupported

    init(json: Any?) {
        guard let dict = json as? [String: Any], let state = dict["state"] as? String else { self = .unavailable; return }
        switch state {
        case "ok":
            if let path = dict["path"] as? String, path.hasPrefix("/") { self = .file(URL(fileURLWithPath: path)) } else { self = .unavailable }
        case "expired": self = .expired
        case "unsupported": self = .unsupported
        default: self = .unavailable
        }
    }
}

enum MediaKind: String, Sendable {
    case photo
    case videoThumb
    /// The video itself, as the official inline player gets it (downloaded and, for E2EE, decrypted).
    case video
}

/// De-duplicates and throttles `window.__zaloChat.resolveMedia` calls: a screenful of retired CDN links
/// must not start dozens of official downloads at once, and the same message is resolved once.
///
/// Queued work is dropped when every view waiting for it is gone (scrolled away), and the newest request
/// goes first, so photos on screen are not stuck behind off-screen dead ones.
@MainActor
final class MediaResolver {
    static let unavailableTTL: TimeInterval = 30

    private final class Flight: @unchecked Sendable {
        var task: Task<MediaResolution?, Never>!
        var waiters = 0
    }
    private final class Waiter: @unchecked Sendable { var released = false }

    private var settled: [String: (resolution: MediaResolution, until: Date)] = [:]
    private var flights: [String: Flight] = [:]
    private var running = 0
    private var queue: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    let maxConcurrent: Int
    var queuedCount: Int { queue.count }

    init(maxConcurrent: Int = 3) { self.maxConcurrent = maxConcurrent }

    /// The remembered verdict for `key`, if any.
    func known(_ key: String) -> MediaResolution? { settled[key]?.resolution }

    /// `force` (the retry button) ignores any remembered verdict except a final "expired": a remembered
    /// "unavailable" is retried, and a remembered file that turned out not to be loadable is looked up again.
    func resolve(key: String, force: Bool = false, run: @escaping @MainActor () async -> MediaResolution) async -> MediaResolution {
        if let known = settled[key], known.until > Date() {
            switch known.resolution {
            case .unavailable where force: break
            case .file where force: break
            case .file(let url) where !FileManager.default.fileExists(atPath: url.path): break
            default: return known.resolution
            }
        }
        let flight: Flight
        if let existing = flights[key] {
            flight = existing
        } else {
            flight = Flight()
            flight.task = Task { @MainActor [weak self] () -> MediaResolution? in
                guard let self, await self.acquire() else { return nil }
                defer { self.release() }
                if Task.isCancelled { return nil }
                return await run()
            }
            flights[key] = flight
        }
        flight.waiters += 1
        let waiter = Waiter()
        let outcome = await withTaskCancellationHandler {
            await flight.task.value
        } onCancel: {
            Task { @MainActor in self.leave(key, flight, waiter) }
        }
        leave(key, flight, waiter)
        guard let resolution = outcome else { return .unavailable }          // dropped before it started
        if flights[key] === flight { flights[key] = nil }
        switch resolution {
        case .unavailable: settled[key] = (resolution, Date().addingTimeInterval(Self.unavailableTTL))
        case .file, .expired, .unsupported: settled[key] = (resolution, .distantFuture)
        }
        if settled.count > 2000 { settled = settled.filter { $0.value.until > Date() } }
        return resolution
    }

    /// One waiter left; with none remaining the flight is cancelled (it only dies if it has not started).
    private func leave(_ key: String, _ flight: Flight, _ waiter: Waiter) {
        guard !waiter.released else { return }
        waiter.released = true
        flight.waiters -= 1
        if flight.waiters <= 0 {
            if flights[key] === flight { flights[key] = nil }
            flight.task.cancel()
        }
    }

    /// Takes a slot; false when cancelled while queued. Newest waiter is served first.
    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if running < maxConcurrent { running += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                queue.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in
                guard let index = self.queue.firstIndex(where: { $0.id == id }) else { return }
                self.queue.remove(at: index).continuation.resume(returning: false)
            }
        }
    }

    private func release() {
        if let next = queue.popLast() { next.continuation.resume(returning: true) } else { running -= 1 }
    }
}

extension ZaloEngine {
    /// Media the user opened is kept, if keeping is on (`MediaKeeper`): the cache it was opened from is emptied some day.
    func keepOpened(_ conversationId: String, _ messageId: String, _ kind: LocalMedia.Kind, file: URL, name: String? = nil) {
        guard mediaKeeper.isOn else { return }
        Task { await mediaKeeper.opened(conversationId, messageId, kind, file: file, name: name) }
    }

    /// A photo in the viewer is only in the URL cache: written out for as long as keeping it takes.
    func keepOpenedPhoto(_ conversationId: String, _ messageId: String, url: URL) async {
        guard mediaKeeper.isOn, !url.isFileURL, let data = try? await MediaLoader.shared.data(for: url) else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-keep-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? await Task.detached { try data.write(to: file, options: .withoutOverwriting) }.value) != nil else { return }
        await mediaKeeper.opened(conversationId, messageId, .photo, file: file)
    }

    /// Asks for an item that is nowhere on this Mac: photos and videos through Zalo's own downloader, files and voice messages
    /// the way they are downloaded when the user opens them.
    func fetchMedia(_ item: MediaItem) async -> MediaKeeper.Fetched {
        guard let host, let data = try? JSONSerialization.data(withJSONObject: [item.conv, item.msgId, item.kind.rawValue]),
              let args = String(data: data, encoding: .utf8) else { return .notWorking }
        let media = item.kind == .photo || item.kind == .video
        let call = media ? "resolveMedia" : "mediaLink"
        let json = await host.evaluate("const c = window.__zaloChat; if (!c || !c.\(call)) return {state: 'unavailable', reason: 'modules'}; return await c.\(call)(...\(args));") as? [String: Any]
        guard !media, json?["state"] as? String == "ok", let url = (json?["url"] as? String).flatMap(URL.init(string:)) else { return MediaKeeper.Fetched(json: json) }
        do {
            let name = json?["name"] as? String ?? ""
            return .file(try await MediaLoader.shared.localFile(for: url), name: name.isEmpty ? nil : name)
        } catch MediaLoader.LoadError.http(let code) {
            return MediaKeeper.Fetched(json: ["state": "unavailable", "reason": "http-\(code)"])
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
            return .offline
        } catch {
            return .unavailable("other")
        }
    }

    /// A copy in the account's local media folder; a video there without a thumbnail of its own gets a poster.
    private func localFile(conversationId: String, messageId: String, kind: MediaKind) async -> URL? {
        switch kind {
        case .photo: return localMedia.file(conversationId, messageId, .photo)
        case .video: return localMedia.file(conversationId, messageId, .video)
        case .videoThumb:
            if let thumb = localMedia.file(conversationId, messageId, .videoThumb) { return thumb }
            guard let video = localMedia.file(conversationId, messageId, .video) else { return nil }
            return await VideoPoster.poster(for: video, writable: false)
        }
    }

    /// Runs the official image loader for one message (`window.__zaloChat.resolveMedia`): local copy →
    /// hd/normal/ori candidates through the official download path (incl. the Zalo Cloud fallback) →
    /// "expired" past the official shelf life. Used when the plain CDN link failed to load.
    func resolveMedia(conversationId: String, messageId: String, kind: MediaKind = .photo, force: Bool = false) async -> MediaResolution {
        if !force, let local = await localFile(conversationId: conversationId, messageId: messageId, kind: kind) { return .file(local) }
        guard host != nil else { return .unavailable }
        let key = "\(conversationId)|\(messageId)|\(kind.rawValue)"
        // A retry after a downloaded file failed to decode: that file is bad, remove it so it is fetched again.
        if force, case .file(let bad)? = mediaResolver.known(key), MediaLoader.isOwnLocalFile(bad) {
            try? FileManager.default.removeItem(at: bad)
        }
        return await mediaResolver.resolve(key: key, force: force) { [weak self] in
            guard let self, let host = self.host else { return .unavailable }
            let args = [conversationId, messageId, kind.rawValue] as [Any]
            guard let data = try? JSONSerialization.data(withJSONObject: args, options: [.fragmentsAllowed]),
                  let json = String(data: data, encoding: .utf8) else { return .unavailable }
            let script = "const c = window.__zaloChat; if (!c || !c.resolveMedia) return {state: 'unavailable', reason: 'missing'}; return await c.resolveMedia(...\(json));"
            let result = await host.evaluate(script)
            var resolution = MediaResolution(json: result)
            // The Zalo Cloud fallback for a dead video thumbnail link saves the video itself at the thumbnail path.
            if kind == .videoThumb, case .file(let file) = resolution, VideoPoster.isVideo(file) {
                resolution = await VideoPoster.poster(for: file).map(MediaResolution.file) ?? .unavailable
                EngineLog.shared.write("resolveMedia videoThumb is a video → poster \(resolution.logName)")
            }
            EngineLog.shared.write("resolveMedia kind=\(kind.rawValue) → \(resolution.logName)")
            if case .file(let file) = resolution, let local = LocalMedia.Kind(rawValue: kind.rawValue), local != .videoThumb {
                self.keepOpened(conversationId, messageId, local, file: file)
            }
            return resolution
        }
    }
}

extension MediaResolution {
    var logName: String {
        switch self {
        case .file: "file"
        case .expired: "expired"
        case .unavailable: "unavailable"
        case .unsupported: "unsupported"
        }
    }
}

/// First-frame poster for a video file sitting where a thumbnail image was expected.
enum VideoPoster {
    /// ISO-BMFF (`ftyp` box at offset 4: mp4/mov/3gp) — never a decodable image.
    nonisolated static func isVideo(_ file: URL) -> Bool { mimeType(of: file) != nil }

    /// Container MIME type from the `ftyp` major brand; AVFoundation goes by the (here: `.jpg`) extension otherwise.
    nonisolated static func mimeType(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12), head.count == 12,
              head[4..<8].elementsEqual("ftyp".utf8) else { return nil }
        let brand = String(decoding: head[8..<12], as: UTF8.self)
        if brand == "qt  " { return "video/quicktime" }
        if brand.hasPrefix("3g") { return "video/3gpp" }
        return "video/mp4"
    }

    /// `<file>.poster.jpg` next to the video, or in the caches when the video's folder is not Olaz's to write in.
    nonisolated static func posterURL(for video: URL, writable: Bool) -> URL {
        guard !writable else { return video.appendingPathExtension("poster.jpg") }
        let name = SHA256.hash(data: Data(video.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Olaz/posters/\(name).jpg")
    }

    /// The poster of `video`, generated once.
    nonisolated static func poster(for video: URL, writable: Bool = true) async -> URL? {
        let poster = posterURL(for: video, writable: writable)
        try? FileManager.default.createDirectory(at: poster.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fm = FileManager.default
        func modified(_ url: URL) -> Date? { (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        if let made = modified(poster), let source = modified(video), made >= source { return poster }

        guard let mime = mimeType(of: video) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video, options: [AVURLAssetOverrideMIMETypeKey: mime]))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1040, height: 1040)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        guard let (image, _) = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)) else { return nil }

        let temp = poster.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).poster.part")
        guard let dest = CGImageDestinationCreateWithURL(temp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { try? fm.removeItem(at: temp); return nil }
        try? fm.removeItem(at: poster)
        do { try fm.moveItem(at: temp, to: poster) } catch { try? fm.removeItem(at: temp); return nil }
        return poster
    }
}
