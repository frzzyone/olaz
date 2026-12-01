import AppKit
import Foundation
import SQLite3
import Testing
@testable import Olaz

@MainActor
@Suite(.serialized)
struct LocalMediaTests {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-localmedia-\(UUID())")
    var root: URL { base.appendingPathComponent("files") }

    init() throws { try FileManager.default.createDirectory(at: root.appendingPathComponent("a"), withIntermediateDirectories: true) }

    private func put(_ path: String, _ data: Data = Data("x".utf8)) throws { try data.write(to: root.appendingPathComponent(path)) }

    private func index(_ account: String, rows: [(String, String, String, String)], meta: [String: String] = [:]) throws {
        let dir = base.appendingPathComponent("index")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent(account + ".sqlite").path, &db)
        defer { sqlite3_close(db) }
        var sql = "CREATE TABLE meta(key, value); CREATE TABLE media(conv, id, kind, path);"
        for (k, v) in ["version": "1", "account": account, "root": root.path].merging(meta, uniquingKeysWith: { $1 }) { sql += "INSERT INTO meta VALUES('\(k)','\(v)');" }
        for r in rows { sql += "INSERT INTO media VALUES('\(r.0)','\(r.1)','\(r.2)','\(r.3)');" }
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    private func library() -> LocalMedia { LocalMedia(directory: base.appendingPathComponent("index")) }

    @Test func findsTheFileOfAMessage() async throws {
        try put("a/p.jpg")
        try index("1", rows: [("g7", "100", "photo", "a/p.jpg")])
        let media = library()
        defer { media.clear() }
        await media.use(account: "1")?.value
        #expect(media.file("g7", "100", .photo)?.lastPathComponent == "p.jpg")
        #expect(media.file("7", "100", .photo) == nil && media.file("g7", "101", .photo) == nil && media.file("g7", "100", .video) == nil)
        try FileManager.default.removeItem(at: root.appendingPathComponent("a/p.jpg"))
        #expect(media.file("g7", "100", .photo) == nil)
    }

    @Test func neverLeavesTheFolder() async throws {
        try Data("secret".utf8).write(to: base.appendingPathComponent("secret.jpg"))
        try FileManager.default.createDirectory(at: base.appendingPathComponent("files-evil"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: base.appendingPathComponent("files-evil/s.jpg"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.jpg"), withDestinationURL: base.appendingPathComponent("secret.jpg"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("out"), withDestinationURL: base)
        try index("1", rows: [("c", "1", "photo", "../secret.jpg"), ("c", "2", "photo", "link.jpg"), ("c", "3", "photo", "out/secret.jpg"),
                              ("c", "4", "photo", "../files-evil/s.jpg"), ("c", "5", "photo", "a"), ("c", "6", "photo", base.path + "/secret.jpg")])
        let media = library()
        defer { media.clear() }
        await media.use(account: "1")?.value
        for id in 1...6 { #expect(media.file("c", String(id), .photo) == nil, "\(id)") }
        #expect(!MediaLoader.isAllowedLocalFile(base.appendingPathComponent("secret.jpg")))
    }

    @Test func accountsAreSeparate() async throws {
        try put("a/p.jpg")
        try index("1", rows: [("c", "1", "photo", "a/p.jpg")])
        try index("2", rows: [("c", "1", "photo", "a/p.jpg")], meta: ["account": "1"])   // another account's index under this name
        let media = library()
        defer { media.clear() }
        await media.use(account: "1")?.value
        #expect(media.file("c", "1", .photo) != nil)
        await media.use(account: "2")?.value
        #expect(media.file("c", "1", .photo) == nil && MediaLoader.localMediaRoots.isEmpty)
        await media.use(account: "1")?.value
        let engine = ZaloEngine(localMedia: media)
        engine.forgetAccount()
        #expect(media.file("c", "1", .photo) == nil && MediaLoader.localMediaRoots.isEmpty)
        // An index still being read when the account goes must not come up afterwards.
        let late = media.use(account: "1")
        media.clear()
        await late?.value
        #expect(media.file("c", "1", .photo) == nil && MediaLoader.localMediaRoots.isEmpty)
    }

    @Test(arguments: [["version": "2"], ["root": "relative"], ["root": "/"], ["root": "/nonexistent-olaz"]])
    func anIndexItCannotTrustIsIgnored(_ meta: [String: String]) async throws {
        try put("a/p.jpg")
        try index("1", rows: [("c", "1", "photo", "a/p.jpg")], meta: meta)
        let media = library()
        await media.use(account: "1")?.value
        #expect(media.file("c", "1", .photo) == nil && MediaLoader.localMediaRoots.isEmpty)
        #expect(media.use(account: "../1") == nil)
    }

    /// Shown without asking the official client or the network, readable by the loader, and never deletable by a retry.
    @Test func resolvesBeforeTheOfficialClient() async throws {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        try put("a/p.png", NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!)
        try index("1", rows: [("c", "1", "photo", "a/p.png")])
        let media = library()
        defer { media.clear() }
        await media.use(account: "1")?.value
        let harness = try HostHarness(files: ["index.html": "<script>window.seen={main:{}};window.asked=0;window.__zaloChat={resolveMedia(){window.asked++;return {state:'expired'}}}</script>"])
        defer { harness.host.shutdown() }
        let engine = ZaloEngine(localMedia: media)
        engine.adopt(host: harness.host, mainProcess: ZaloMainProcess(platform: ZaloPlatform(appVersion: "0", userData: base)))
        _ = try await harness.load(expecting: ["main"])
        let file = try #require(media.file("c", "1", .photo))
        #expect(await engine.resolveMedia(conversationId: "c", messageId: "1") == .file(file))
        #expect(await harness.host.evaluate("return window.asked") as? Int == 0)
        #expect(MediaLoader.isAllowedLocalFile(file) && !MediaLoader.isOwnLocalFile(file))
        #expect(await MediaLoader.shared.image(for: file, maxPixelSize: 64, cache: false) != nil)
        // The retry of a copy that did not load asks the official client instead.
        #expect(await engine.resolveMedia(conversationId: "c", messageId: "1", force: true) == .expired)
        #expect(FileManager.default.fileExists(atPath: file.path))
        // Anything else goes the official way.
        #expect(await engine.resolveMedia(conversationId: "c", messageId: "2") == .expired)
    }

    /// Web content gets no access to the folder.
    @Test func theBridgeGetsNoAccess() async throws {
        try put("a/p.jpg")
        try index("1", rows: [("c", "1", "photo", "a/p.jpg")])
        let media = library()
        defer { media.clear() }
        let platform = ZaloPlatform(appVersion: "0", userData: base.appendingPathComponent("data"))
        let before = platform.isReadable(root.appendingPathComponent("a/p.jpg").path)
        await media.use(account: "1")?.value
        #expect(platform.isReadable(root.appendingPathComponent("a/p.jpg").path) == before)
        #expect(!platform.readableRoots.contains { root.path.hasPrefix($0 + "/files") || $0 == root.path })
    }

    /// A video's poster must not be written into the user's folder.
    @Test func postersGoToTheCache() {
        let video = root.appendingPathComponent("a/v.mp4")
        let poster = VideoPoster.posterURL(for: video, writable: false)
        #expect(!poster.path.hasPrefix(root.path) && poster.pathExtension == "jpg")
        #expect(VideoPoster.posterURL(for: video, writable: true).path == video.path + ".poster.jpg")
        #expect(VideoPoster.posterURL(for: root.appendingPathComponent("b/v.mp4"), writable: false) != poster)
    }
}
