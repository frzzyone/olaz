import Foundation
import SQLite3
import Testing
@testable import Olaz

/// Zalo's data folder and a media folder, made up. Account 1, me = "0".
@MainActor
private final class Scene {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("olaz-keeper-\(UUID())")
    var data: URL { base.appendingPathComponent("data") }
    var messages: URL { data.appendingPathComponent("sqlite/_production/1/Core/Message") }
    var resource: URL { data.appendingPathComponent("ZaloPC/1/ZaloDownloads/resource") }
    var folder: URL { base.appendingPathComponent("Zalo") }
    var hidden: Set<String>? = []
    let localMedia: LocalMedia
    let keeper: MediaKeeper
    let now = Date.now

    init() throws {
        localMedia = LocalMedia(directory: base.appendingPathComponent("index"))
        keeper = MediaKeeper(localMedia: localMedia, directory: base.appendingPathComponent("index"))
        for url in [messages, resource] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        keeper.interval = nil
        keeper.surroundings = .init(isHidden: { [weak self] id in self?.hidden.map { $0.contains(id) } }, chatName: { $0 == "g1" ? "Gia đình" : "An/../x" }, data: data)
        localMedia.use(account: "1")
        keeper.use(account: "1")
    }

    func sql(_ conv: String, _ sql: String) {
        var db: OpaquePointer?
        sqlite3_open(messages.appendingPathComponent(conv + ".db").path, &db)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(db)))")
    }

    /// cliMsgId is msgId + 1000000000000.
    func message(_ conv: String, _ id: Int, type: Int = 2, from: String = "9", age: TimeInterval = 3600) {
        sql(conv, "CREATE TABLE IF NOT EXISTS message(msgId TEXT PRIMARY KEY, cliMsgId TEXT, msgType INTEGER, sendDttm TEXT, fromUid TEXT);"
            + "INSERT INTO message VALUES('\(id)', '\(Self.cli(id))', \(type), '\(Int(now.addingTimeInterval(-age).timeIntervalSince1970 * 1000))', '\(from)')")
    }
    static func cli(_ id: Int) -> String { String(1_000_000_000_000 + id) }

    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]), mp4 = Data([0, 0, 0, 0x18]) + Data("ftypmp42".utf8) + Data(repeating: 7, count: 40)

    @discardableResult
    func downloaded(_ conv: String, _ id: Int, _ kind: String = "picture", _ data: Data = jpeg, age: TimeInterval = 600) throws -> URL {
        let dir = resource.appendingPathComponent("\(conv)/\(kind)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(Self.cli(id))_9_\(conv)_0123abcd" + (kind == "video" ? "" : ".jxl"))
        try (data + Data("\(conv) \(id) \(kind)".utf8)).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    /// The kept files, relative.
    var files: [String] {
        (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? [])
            .filter { !$0.hasSuffix(".olaz-media.json") && (try? FileManager.default.attributesOfItem(atPath: folder.path + "/" + $0)[.type] as? FileAttributeType) == .typeRegular }.sorted()
    }
    func on() async throws { try await keeper.turnOn(folder: folder) }
    func end() { keeper.clear(); localMedia.clear(); try? FileManager.default.removeItem(at: base) }
}

@Suite(.serialized) @MainActor struct MediaKeeperTests {
    @Test func offMeansNothingHappens() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        await s.keeper.pass()
        await s.keeper.opened("g1", "1", .photo, file: try s.downloaded("g1", 1))
        #expect(!FileManager.default.fileExists(atPath: s.folder.path) && s.keeper.status == .off)
        #expect(!FileManager.default.fileExists(atPath: s.base.appendingPathComponent("index/1.kept.sqlite").path))
    }

    @Test func whatZaloDownloadedIsKeptAndShown() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); s.message("g1", 2, from: "0"); s.message("g1", 3, type: 18); s.message("7", 4, type: 19); s.message("7", 5)
        s.message("g1", 6, type: 1)
        try s.downloaded("g1", 1); try s.downloaded("g1", 2); try s.downloaded("g1", 3); try s.downloaded("g1", 3, "video", Scene.mp4); try s.downloaded("7", 4, "file", Data("%PDF".utf8))
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(kept: 4, waiting: 1) && s.keeper.status == .idle)
        #expect(s.files.count == 4 && s.files.filter { $0.hasPrefix("Gia đình/") || $0.precomposedStringWithCanonicalMapping.hasPrefix("Gia đình/") }.count == 3)
        #expect(s.files.allSatisfy { !$0.split(separator: "/").contains("..") && !$0.contains("10000000000") }, "\(s.files)")
        #expect(s.files.contains { $0.contains(" me ") && $0.hasSuffix(".jpg") } && s.files.contains { $0.hasSuffix(".mp4") })
        // Both ids the app may use, and not under another chat or kind.
        for id in ["1", Scene.cli(1)] { #expect(s.localMedia.file("g1", id, .photo).map { try? Data(contentsOf: $0) } == Scene.jpeg + Data("g1 1 picture".utf8)) }
        #expect(s.localMedia.file("g1", "3", .video) != nil && s.localMedia.file("7", "4", .file) != nil)
        #expect(s.localMedia.file("7", "1", .photo) == nil && s.localMedia.file("g1", "1", .video) == nil)
        #expect(MediaLoader.isAllowedLocalFile(try #require(s.localMedia.file("g1", "1", .photo))))
        // Nothing twice.
        await s.keeper.pass()
        #expect(s.files.count == 4)
    }

    @Test func keptMediaSurvivesZaloDeletingItsCopyAndARestart() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); let zalo = try s.downloaded("g1", 1)
        try await s.on()
        await s.keeper.pass()
        try FileManager.default.removeItem(at: zalo)
        s.sql("g1", "DELETE FROM message")
        await s.keeper.pass()
        let next = LocalMedia(directory: s.base.appendingPathComponent("index")), keeper = MediaKeeper(localMedia: next, directory: s.base.appendingPathComponent("index"))
        defer { keeper.clear(); next.clear() }
        keeper.interval = nil
        await next.use(account: "1")?.value
        keeper.use(account: "1")
        #expect(next.file("g1", "1", .photo) != nil && next.file("g1", Scene.cli(1), .photo) != nil && keeper.counts.kept == 1 && keeper.isOn)
        // Turned off: still shown.
        keeper.turnOff()
        #expect(next.file("g1", "1", .photo) != nil && !keeper.isOn)
        keeper.clear()
        keeper.use(account: "1")
        #expect(!keeper.isOn && next.file("g1", "1", .photo) != nil)
    }

    @Test func aFileThatMayStillGrowWaits() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1, age: 5)
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(waiting: 1) && s.files.isEmpty)
    }

    @Test func onlyTheLastTwoWeeksAreListed() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1, age: 15 * 86400); s.message("g1", 2, age: 13 * 86400)
        try s.downloaded("g1", 1); try s.downloaded("g1", 2)
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(kept: 1) && s.files.count == 1)
    }

    @Test func theWrongContentIsNotKept() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1, "picture", Data("<html>404".utf8))
        s.message("g1", 2, type: 18); try s.downloaded("g1", 2, "video", Data("<html>404".utf8))
        try await s.on()
        for _ in 0..<3 { await s.keeper.pass() }
        #expect(s.files.isEmpty && s.keeper.counts == .init(waiting: 1, failed: 1), "\(s.keeper.counts)")
        s.keeper.retryFailed()
        #expect(s.keeper.counts == .init(waiting: 2))
    }

    // MARK: Hidden chats

    @Test func hiddenChatsAreLeftOut() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1); s.message("7", 2); try s.downloaded("7", 2)
        s.hidden = ["7"]
        try await s.on()
        await s.keeper.pass()
        #expect(s.files.count == 1 && s.keeper.counts == .init(kept: 1), "no trace of it in the counts either")
        await s.keeper.opened("7", "2", .photo, file: try s.downloaded("7", 2))
        #expect(s.files.count == 1)
    }

    @Test func nothingIsKeptWhileTheHiddenListIsUnknown() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); let file = try s.downloaded("g1", 1)
        s.hidden = nil
        try await s.on()
        await s.keeper.pass()
        await s.keeper.opened("g1", "1", .photo, file: file)
        #expect(s.files.isEmpty && s.keeper.status == .paused(.hiddenUnknown) && s.keeper.counts == .init())
        s.hidden = []
        await s.keeper.pass()
        #expect(s.files.count == 1 && s.keeper.status == .idle)
    }

    @Test func aChatHiddenWhileQueuedIsForgotten() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("7", 1)
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(waiting: 1))
        s.hidden = ["7"]
        try s.downloaded("7", 1)
        await s.keeper.pass()
        #expect(s.files.isEmpty && s.keeper.counts == .init())
    }

    @Test func whatWasKeptBeforeHidingStaysCounted() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("7", 1); s.message("7", 2); try s.downloaded("7", 1)
        try await s.on()
        await s.keeper.pass()
        s.hidden = ["7"]
        await s.keeper.pass()
        #expect(s.files.count == 1 && s.keeper.counts == .init(kept: 1))
    }

    /// Hidden between the choice and the writing: asked again right before.
    @Test func aChatHiddenAtTheLastMomentIsNotWritten() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("7", 1); let file = try s.downloaded("7", 1)
        try await s.on()
        var asked = 0
        // pass: is the list known, may it be listed, may it be kept, right before writing.
        s.keeper.surroundings.isHidden = { _ in asked += 1; return asked > 3 }
        await s.keeper.pass()
        #expect(s.files.isEmpty && asked >= 4)
        asked = 2      // opened: first, and right before writing
        await s.keeper.opened("7", "1", .photo, file: file)
        #expect(s.files.isEmpty && asked == 4)
    }

    /// Not even in the index, when the round ends early.
    @Test func hiddenChatsLeaveNoTraceInTheIndex() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1, age: 60); try s.downloaded("g1", 1); s.message("7", 2); try s.downloaded("7", 2)
        s.hidden = ["7"]
        try await s.on()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: s.folder.path)
        await s.keeper.pass()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.folder.path)
        #expect(s.keeper.status == .paused(.refused))
        var db: OpaquePointer?, rows: OpaquePointer?
        sqlite3_open(s.base.appendingPathComponent("index/1.kept.sqlite").path, &db)
        sqlite3_prepare_v2(db, "SELECT (SELECT COUNT(*) FROM items WHERE conv = '7') + (SELECT COUNT(*) FROM chats WHERE conv = '7')", -1, &rows, nil)
        #expect(sqlite3_step(rows) == SQLITE_ROW && sqlite3_column_int(rows, 0) == 0)
        sqlite3_finalize(rows); sqlite3_close(db)
    }

    @Test func turnedOffMeansNothingMoreIsKept() async throws {
        let s = try Scene(); defer { s.end() }
        try await s.on()
        await s.keeper.pass()
        s.keeper.turnOff()
        s.message("g1", 1); let file = try s.downloaded("g1", 1)
        await s.keeper.pass()
        await s.keeper.opened("g1", "1", .photo, file: file)
        #expect(s.files.isEmpty && s.keeper.status == .off && s.keeper.counts == .init())
    }

    // MARK: Opened

    @Test func openedMediaIsKeptWhateverItsAge() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1, type: 19, from: "0", age: 400 * 86400)
        let file = s.base.appendingPathComponent("cached-no-name")
        try Data("%PDF-1".utf8).write(to: file)
        try await s.on()
        await s.keeper.opened("g1", Scene.cli(1), .file, file: file, name: "Hợp đồng.pdf")
        let kept = try #require(s.files.first)
        #expect(s.files.count == 1 && kept.precomposedStringWithCanonicalMapping.contains(" me Hợp đồng ") && kept.hasSuffix(".pdf"))
        #expect(s.localMedia.file("g1", "1", .file) != nil && s.localMedia.file("g1", Scene.cli(1), .file) != nil)
        // Opened again, now from the folder itself; and one that belongs to no message.
        await s.keeper.opened("g1", "1", .file, file: try #require(s.localMedia.file("g1", "1", .file)))
        await s.keeper.opened("g1", "999", .file, file: file)
        await s.keeper.opened("g1", "1", .video, file: file)
        s.message("g1", 2, type: 18)
        await s.keeper.opened("g1", "2", .video, file: file)   // not a video, whatever it was opened as
        #expect(s.files.count == 1)
    }

    @Test func anOpenedItemIsNotKeptTwice() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); let file = try s.downloaded("g1", 1)
        try await s.on()
        await s.keeper.opened("g1", "1", .photo, file: file)
        try FileManager.default.removeItem(at: file)
        await s.keeper.pass()
        #expect(s.files.count == 1 && s.keeper.counts == .init(kept: 1), "\(s.keeper.counts)")
    }

    // MARK: Folder states

    @Test func aMissingFolderPausesAndIsNeverReplaced() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        try await s.on()
        let away = s.base.appendingPathComponent("away")
        try FileManager.default.moveItem(at: s.folder, to: away)
        await s.keeper.pass()
        #expect(s.keeper.status == .paused(.folderMissing) && !FileManager.default.fileExists(atPath: s.folder.path))
        // Neither by switching it on again.
        s.keeper.turnOff()
        await #expect(throws: MediaFolder.Failure.missing) { try await s.on() }
        #expect(!FileManager.default.fileExists(atPath: s.folder.path))
        // It comes back.
        try FileManager.default.moveItem(at: away, to: s.folder)
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(kept: 1) && s.keeper.status == .idle)
    }

    @Test func anotherFolderInItsPlaceIsNotUsed() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        try await s.on()
        try FileManager.default.removeItem(at: s.folder)
        try FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
        await s.keeper.pass()
        #expect(s.keeper.status == .paused(.otherFolder) && s.files.isEmpty)
        // Neither another media folder of the same account.
        try FileManager.default.removeItem(at: s.folder)
        _ = try MediaFolder.create(at: s.folder, account: "1")
        await s.keeper.pass()
        #expect(s.keeper.status == .paused(.otherFolder) && s.files.isEmpty)
    }

    @Test func aMovedFolderIsFoundByChoosingIt() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        try await s.on()
        await s.keeper.pass()
        let moved = s.base.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: s.folder, to: moved)
        #expect(s.localMedia.file("g1", "1", .photo) == nil)
        try await s.keeper.turnOn(folder: moved)
        #expect(s.localMedia.file("g1", "1", .photo)?.path.contains("/moved/") == true)
        // A folder that is not it: refused, and nothing is written into it.
        let other = s.base.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        await #expect(throws: MediaFolder.Failure.notOurs) { try await s.keeper.turnOn(folder: other) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty && s.keeper.folder == moved)
        _ = try MediaFolder.create(at: other, account: "1")   // this account's, but not the one that holds what is kept
        await #expect(throws: MediaFolder.Failure.notOurs) { try await s.keeper.turnOn(folder: other) }
    }

    @Test func aReadOnlyFolderPauses() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        try await s.on()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: s.folder.path)
        await s.keeper.pass()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.folder.path)
        #expect(s.keeper.status == .paused(.refused) && s.keeper.counts.failed == 0)
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(kept: 1))
    }

    @Test func aFolderWithOtherFilesIsRefused() async throws {
        let s = try Scene(); defer { s.end() }
        try FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: s.folder.appendingPathComponent("mine.txt"))
        await #expect(throws: MediaFolder.Failure.notEmpty) { try await s.on() }
        #expect(!s.keeper.isOn && s.keeper.folder == nil)
    }

    // MARK: Accounts

    @Test func accountsAreSeparate() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        try await s.on()
        await s.keeper.pass()
        s.keeper.clear()
        #expect(s.localMedia.file("g1", "1", .photo) == nil)
        s.localMedia.clear()
        #expect(s.keeper.status == .off && s.keeper.folder == nil && s.keeper.counts == .init() && s.localMedia.file("g1", "1", .photo) == nil)
        #expect(MediaLoader.localMediaRoots.isEmpty)
        s.localMedia.use(account: "2"); s.keeper.use(account: "2")
        #expect(!s.keeper.isOn && s.localMedia.file("g1", "1", .photo) == nil)
        await #expect(throws: MediaFolder.Failure.notOurs) { try await s.on() }
        // An index that says it is someone else's.
        try FileManager.default.copyItem(at: s.base.appendingPathComponent("index/1.kept.sqlite"), to: s.base.appendingPathComponent("index/3.kept.sqlite"))
        s.keeper.use(account: "3")
        #expect(s.keeper.status == .paused(.damaged) && s.keeper.folder == nil)
    }

    @Test func aDamagedIndexIsShownAndLeftAlone() async throws {
        let s = try Scene(); defer { s.end() }
        s.keeper.clear()
        try FileManager.default.createDirectory(at: s.base.appendingPathComponent("index"), withIntermediateDirectories: true)
        let url = s.base.appendingPathComponent("index/1.kept.sqlite"), junk = Data(repeating: 65, count: 8192)
        try junk.write(to: url)
        s.keeper.use(account: "1")
        #expect(s.keeper.status == .paused(.damaged))
        await #expect(throws: (any Error).self) { try await s.on() }
        #expect(try Data(contentsOf: url) == junk)
    }

    @Test func aChatIdCannotLeaveTheMessageFolder() throws {
        let s = try Scene(); defer { s.end() }
        s.message("x", 1)
        try FileManager.default.moveItem(at: s.messages.appendingPathComponent("x.db"), to: s.messages.deletingLastPathComponent().appendingPathComponent("x.db"))
        #expect(ZaloMedia.item(messages: s.messages, conv: "../x", id: "1", kind: .photo, account: "1") == nil)
    }

    @Test func leavingTheAccountHidesWhatIsKept() throws {
        let s = try Scene(); defer { s.end() }
        try FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
        try Scene.jpeg.write(to: s.folder.appendingPathComponent("a.jpg"))
        s.localMedia.useKept(.init(root: s.folder.path, paths: [LocalMedia.key("g1", "1", "photo"): "a.jpg"]))
        #expect(s.localMedia.file("g1", "1", .photo) != nil)
        s.localMedia.clear()
        #expect(s.localMedia.file("g1", "1", .photo) == nil && MediaLoader.localMediaRoots.isEmpty)
    }

    @Test func signingOutDuringAPassStopsIt() async throws {
        let s = try Scene(); defer { s.end() }
        for id in 1...30 { s.message("g1", id); try s.downloaded("g1", id) }
        try await s.on()
        let pass = Task { await s.keeper.pass() }
        while s.keeper.counts.kept < 1 { await Task.yield() }
        s.keeper.clear()
        s.hidden = nil        // as after a sign-out
        let written = s.files.count
        await pass.value
        #expect(s.files.count <= written + 1 && written < 30 && s.keeper.counts == .init() && s.keeper.status == .off)
        s.keeper.use(account: "1")
        #expect(s.keeper.counts.kept + s.keeper.counts.waiting == 30, "nothing of the account's list was lost")
    }

    // MARK: Zalo's databases

    @Test func anUnknownLayoutIsNotTakenForNothingNew() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        s.sql("7", "CREATE TABLE message(id TEXT, kind TEXT)")
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.status == .paused(.unreadable))
        s.sql("7", "DROP TABLE message")       // a chat's database that was just made
        await s.keeper.pass()
        #expect(s.keeper.status == .idle && s.keeper.counts == .init(kept: 1))
        // No message store at all.
        try FileManager.default.removeItem(at: s.messages)
        await s.keeper.pass()
        #expect(s.keeper.status == .paused(.unreadable))
    }

    @Test func messagesThatComeLaterAreFound() async throws {
        let s = try Scene(); defer { s.end() }
        try await s.on()
        await s.keeper.pass()
        s.message("g1", 1); try s.downloaded("g1", 1)
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(kept: 1))
    }

    @Test func aBusyDatabaseIsWaitedForOrReported() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1)
        var db: OpaquePointer?
        sqlite3_open(s.messages.appendingPathComponent("g1.db").path, &db)
        sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil)
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.status == .paused(.unreadable))
        sqlite3_exec(db, "COMMIT", nil, nil, nil); sqlite3_close(db)
        await s.keeper.pass()
        #expect(s.keeper.status == .idle && s.keeper.counts == .init(waiting: 1))
    }

    @Test func linksInZalosFolderAreNotFollowed() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1)
        let secret = s.base.appendingPathComponent("secret"), dir = s.resource.appendingPathComponent("g1/picture")
        try Scene.jpeg.write(to: secret)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("\(Scene.cli(1))_9.jpg"), withDestinationURL: secret)
        s.message("g1", 2)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("\(Scene.cli(2))_9/x"), withIntermediateDirectories: true)
        var old = [timeval](repeating: timeval(tv_sec: Int(s.now.timeIntervalSince1970) - 600, tv_usec: 0), count: 2)
        #expect(lutimes(dir.appendingPathComponent("\(Scene.cli(1))_9.jpg").path, &old) == 0)
        #expect(ZaloMedia.downloads(s.resource).isEmpty)
        s.message("g1", 3); try s.downloaded("g1", 3, "thumb")     // not the photo
        try await s.on()
        for _ in 0..<4 { await s.keeper.pass() }
        #expect(s.files.isEmpty && s.keeper.counts == .init(waiting: 3), "\(s.keeper.counts)")
    }

    @Test func rescuedMediaOfNewMessagesIsTaken() async throws {
        let s = try Scene(); defer { s.end() }
        let rescue = s.base.appendingPathComponent("rescue"), index = s.base.appendingPathComponent("index")
        try FileManager.default.createDirectory(at: rescue, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        try Scene.jpeg.write(to: rescue.appendingPathComponent("a.jpg"))
        var db: OpaquePointer?
        sqlite3_open(index.appendingPathComponent("1.sqlite").path, &db)
        sqlite3_exec(db, "CREATE TABLE meta(key, value); CREATE TABLE media(conv, id, kind, path); INSERT INTO meta VALUES('version','1'),('account','1'),('root','\(rescue.path)'); INSERT INTO media VALUES('g1','1','photo','a.jpg')", nil, nil, nil)
        sqlite3_close(db)
        s.keeper.clear(); s.localMedia.clear()
        await s.localMedia.use(account: "1")?.value
        s.keeper.use(account: "1")
        s.message("g1", 1)
        try await s.on()
        await s.keeper.pass()
        #expect(s.keeper.counts == .init(kept: 1) && s.localMedia.file("g1", "1", .photo)?.path.contains("/Zalo/") == true)
        #expect(s.localMedia.rescued("g1", "1", .photo) != nil, "the original is untouched")
    }

    @Test func logsHoldNoNamesOrIds() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1, "picture", Data("<html>404".utf8))
        try await s.on()
        await s.keeper.pass()
        try FileManager.default.removeItem(at: s.folder)
        await s.keeper.pass()
        EngineLog.shared.flush()
        let log = try String(contentsOf: EngineLog.shared.url, encoding: .utf8)
        #expect(log.contains("media keeper: photo failed") && log.contains("media keeper: paused"))
        for secret in ["Gia đình", Scene.cli(1), s.base.lastPathComponent, "g1"] { #expect(!log.split(separator: "\n").filter { $0.contains("media keeper") }.joined().contains(secret)) }
    }
}

@Suite struct MediaPlaceTests {
    @Test func theSuggestionIsGoogleDriveOrDocuments() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("olaz-home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(MediaPlace.suggested(home: home).path == home.path + "/Documents/Zalo")
        let drive = home.appendingPathComponent("Library/CloudStorage/GoogleDrive-a@b.c")
        for name in [".shortcuts", "Drive của tôi"] { try FileManager.default.createDirectory(at: drive.appendingPathComponent(name), withIntermediateDirectories: true) }
        #expect(MediaPlace.suggested(home: home).path.precomposedStringWithCanonicalMapping == drive.path + "/Drive của tôi/Zalo")
        #expect(MediaPlace.cloud(drive.appendingPathComponent("x"), home: home) == "Google Drive")
        #expect(MediaPlace.cloud(home.appendingPathComponent("Library/CloudStorage/Nextcloud-x/y"), home: home) == "Nextcloud")
        #expect(MediaPlace.cloud(home.appendingPathComponent("Pictures/Zalo"), home: home) == nil)
    }
}
