import Foundation

/// Read-only access to an Electron `app.asar` archive.
///
/// Olaz does not ship VNG's client code. It reads the official renderer
/// (`pc-dist/…`) directly out of the official Zalo PC's `app.asar`, which
/// `ZaloRuntimeInstaller` fetches from VNG into Olaz's own folder (`ZaloRuntime`),
/// so the protocol, crypto and sync logic are Zalo's own.
///
/// Format: `[u32 4][u32 headerPickleSize]` then a pickle `[u32 payload][u32 jsonLen][json]`;
/// file offsets in the JSON header are relative to `8 + headerPickleSize`.
/// Entries flagged `unpacked` live beside the archive; the installer does not copy those, so they are not served.
/// The header is not trusted: a damaged archive must be an error, because it is read at every launch.
final class AsarArchive: @unchecked Sendable {
    enum AsarError: LocalizedError {
        case unreadable(URL)
        case badHeader

        var errorDescription: String? {
            switch self {
            case .unreadable(let url): "Không đọc được \(url.path)"
            case .badHeader: "app.asar không hợp lệ"
            }
        }
    }

    let url: URL
    private let data: Data
    private let base: Int
    private var entries: [String: Range<Int>] = [:]

    init(url: URL) throws {
        self.url = url
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else {
            throw AsarError.unreadable(url)
        }
        self.data = data
        guard data.count > 16 else { throw AsarError.badHeader }
        let headerPickleSize = Int(data.u32(at: 4))
        let jsonLength = Int(data.u32(at: 12))
        guard 16 + jsonLength <= data.count else { throw AsarError.badHeader }
        let header = data.subdata(in: 16..<(16 + jsonLength))
        guard Self.isShallow(header), let json = try? JSONSerialization.jsonObject(with: header) as? [String: Any]
        else { throw AsarError.badHeader }
        base = 8 + headerPickleSize
        guard base <= data.count else { throw AsarError.badHeader }
        index(json, prefix: "")
    }

    /// JSONSerialization recurses per level and overflows the stack of a background thread at a few hundred.
    private static func isShallow(_ json: Data) -> Bool {
        var depth = 0, inString = false, escaped = false
        for byte in json {
            if escaped { escaped = false; continue }
            switch byte {
            case UInt8(ascii: "\\") where inString: escaped = true
            case UInt8(ascii: "\""): inString.toggle()
            case UInt8(ascii: "{") where !inString, UInt8(ascii: "[") where !inString:
                depth += 1
                if depth > 128 { return false }
            case UInt8(ascii: "}") where !inString, UInt8(ascii: "]") where !inString: depth -= 1
            default: break
            }
        }
        return true
    }

    private func index(_ node: [String: Any], prefix: String) {
        guard let files = node["files"] as? [String: Any] else { return }
        for (name, value) in files where !name.isEmpty && name != "." && name != ".." && !name.contains("/") {
            guard let child = value as? [String: Any] else { continue }
            let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
            if child["files"] != nil {
                index(child, prefix: path)
            } else if child["unpacked"] as? Bool != true, let range = byteRange(of: child) {
                entries[path] = range
            }
        }
    }

    private func byteRange(of entry: [String: Any]) -> Range<Int>? {
        guard let number = entry["size"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let size = Int(exactly: number.doubleValue),
              let offset = (entry["offset"] as? String).flatMap({ Int($0) }),
              offset >= 0, size >= 0, size <= data.count - base, offset <= data.count - base - size else { return nil }
        return base + offset..<base + offset + size
    }

    func contains(_ path: String) -> Bool { entries[normalize(path)] != nil }

    /// Bytes of a file inside the archive, e.g. `pc-dist/login.html`.
    func read(_ path: String) -> Data? {
        let key = normalize(path)
        return entries[key].map { data.subdata(in: $0) }
    }

    func paths(withPrefix prefix: String) -> [String] {
        entries.keys.filter { $0.hasPrefix(prefix) }.sorted()
    }

    private func normalize(_ path: String) -> String {
        var p = path.removingPercentEncoding ?? path
        while p.hasPrefix("/") { p.removeFirst() }
        return p
    }
}

private extension Data {
    func u32(at offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }.littleEndian
    }
}

/// Locates the official client the runtime loads code from.
enum OfficialZaloInstall {
    /// The runtime Olaz installed (`ZaloRuntime.current`), laid out like Zalo.app's `Contents/`.
    static var defaultAppURL: URL { ZaloRuntime.current }

    struct Info {
        let appURL: URL
        let version: String
        /// The API client version this runtime's official main reports (User-Agent, `?client_version=`).
        let clientVersion: String
        let asar: AsarArchive
    }

    static func locate(appURL: URL = defaultAppURL) throws -> Info {
        let asarURL = appURL.appendingPathComponent("Contents/Resources/app.asar")
        let plist = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))
        let version = plist?["CFBundleShortVersionString"] as? String ?? "?"
        let asar = try AsarArchive(url: asarURL)
        let clientVersion = asar.read("main-dist/main.js").flatMap(Self.clientVersion(fromMainJS:))
            ?? ClientFingerprint.defaultClientVersion
        return Info(appURL: appURL, version: version, clientVersion: clientVersion, asar: asar)
    }

    /// `getClientVersion:function(){return 694}` in the main bundle — the number official main
    /// puts in the User-Agent and the page query. Read from the runtime so a newer installed
    /// runtime keeps reporting its own number instead of the pinned build's.
    static func clientVersion(fromMainJS data: Data) -> String? {
        guard let source = String(data: data, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #"getClientVersion:function\(\)\{return (\d+)\}"#),
              let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(match.range(at: 1), in: source) else { return nil }
        return String(source[range])
    }
}
