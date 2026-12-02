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
    /// Chats whose name is not known yet.
    var unnamed: Set<String> = []
    let localMedia: LocalMedia
    let keeper: MediaKeeper
    let now = Date.now

    init() throws {
        localMedia = LocalMedia(directory: base.appendingPathComponent("index"))
        keeper = MediaKeeper(localMedia: localMedia, directory: base.appendingPathComponent("index"))
        for url in [messages, resource] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        keeper.interval = nil
        keeper.surroundings = .init(isHidden: { [weak self] id in self?.hidden.map { $0.contains(id) } }, chatName: { [weak self] id in self?.unnamed.contains(id) == true ? nil : id == "g1" ? "Gia đình" : "An/../x" }, data: data)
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

    /// The chat's folder gets its name once, so it waits for the name.
    @Test func aChatWhoseNameIsNotKnownYetWaits() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        s.unnamed = ["g1"]
        try await s.on()
        await s.keeper.pass()
        #expect(s.files.isEmpty && s.keeper.counts == .init(waiting: 1))
        s.unnamed = []
        await s.keeper.pass()
        #expect(s.files.count == 1 && s.files[0].precomposedStringWithCanonicalMapping.hasPrefix("Gia đình/"), "\(s.files)")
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

    @Test func openedVideosAndVoiceMessagesAreKept() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1, type: 18, age: 300 * 86400); s.message("g1", 2, type: 3, from: "0", age: 300 * 86400)
        let video = s.base.appendingPathComponent("played"), voice = s.base.appendingPathComponent("heard.m4a")
        try Scene.mp4.write(to: video); try Data("....ftypM4A ".utf8).write(to: voice)
        try await s.on()
        await s.keeper.opened("g1", "1", .video, file: video)
        await s.keeper.opened("g1", "2", .voice, file: voice)
        #expect(s.files.count == 2 && s.keeper.counts == .init(kept: 2), "\(s.files) \(s.keeper.counts)")
        #expect(s.localMedia.file("g1", "1", .video).map { try? Data(contentsOf: $0) } == Scene.mp4)
        #expect(s.localMedia.file("g1", "2", .voice)?.path.contains(" me ") == true)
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

/// All that was rescued into the folder, and the folder to another place.
@Suite(.serialized) @MainActor struct MediaKeeperCopyTests {
    /// Rescued: photo 1 and video 3 (with preview) of g1, document 4 of 7, and one file that belongs to no message.
    private func rescued(_ s: Scene, extra: Int = 0) async throws {
        let rescue = s.base.appendingPathComponent("rescue"), index = s.base.appendingPathComponent("index")
        for url in [rescue, index] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        for (name, data) in [("a.jpg", Scene.jpeg + Data("a".utf8)), ("t.jpg", Scene.jpeg + Data("t".utf8)), ("v.mp4", Scene.mp4), ("Hợp đồng.pdf", Data("%PDF".utf8)), ("lost.jpg", Scene.jpeg)] {
            try data.write(to: rescue.appendingPathComponent(name))
        }
        s.message("g1", 1, age: 900 * 86400); s.message("g1", 3, type: 18, from: "0", age: 800 * 86400); s.message("7", 4, type: 19, age: 700 * 86400)
        var rows = [("g1", "1", "photo", "a.jpg"), ("g1", Scene.cli(1), "photo", "a.jpg"), ("g1", "3", "video", "v.mp4"), ("g1", Scene.cli(3), "video", "v.mp4"),
                    ("g1", "3", "videoThumb", "t.jpg"), ("7", "4", "file", "Hợp đồng.pdf"), ("g1", "77", "photo", "a.jpg")]   // 77: an id the message does not have any more
        for n in 0..<extra {
            try (Scene.jpeg + Data("e\(n)".utf8)).write(to: rescue.appendingPathComponent("e\(n).jpg"))
            s.message("g1", 100 + n, age: 600 * 86400)
            rows.append(("g1", String(100 + n), "photo", "e\(n).jpg"))
        }
        var db: OpaquePointer?
        sqlite3_open(index.appendingPathComponent("1.sqlite").path, &db)
        sqlite3_exec(db, "CREATE TABLE meta(key, value); CREATE TABLE media(conv, id, kind, path); INSERT INTO meta VALUES('version','1'),('account','1'),('root','\(rescue.path)')", nil, nil, nil)
        for r in rows { sqlite3_exec(db, "INSERT INTO media VALUES('\(r.0)','\(r.1)','\(r.2)','\(r.3)')", nil, nil, nil) }
        sqlite3_close(db)
        s.keeper.clear(); s.localMedia.clear()
        await s.localMedia.use(account: "1")?.value
        s.keeper.use(account: "1")
    }
    private func content(_ s: Scene, _ conv: String, _ id: String, _ kind: LocalMedia.Kind) -> Data? { s.localMedia.file(conv, id, kind).flatMap { try? Data(contentsOf: $0) } }
    private func inFolder(_ s: Scene, _ conv: String, _ id: String, _ kind: LocalMedia.Kind, _ name: String = "Zalo") -> Bool { s.localMedia.file(conv, id, kind)?.path.contains("/\(name)/") == true }

    @Test func rescuedMediaIsBroughtIn() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        #expect(s.keeper.rescuedLeft() == 0, "nothing to offer before it is on")
        try await s.on()
        s.keeper.turnOff()
        #expect(s.keeper.rescuedLeft() == 0)
        try await s.on()
        #expect(s.keeper.rescuedLeft() == 4)
        await s.keeper.bringIn()
        #expect(s.keeper.copying == nil && s.keeper.lastCopy == .init(done: 4, total: 4, failed: 0, unlinked: 1) && s.keeper.rescuedLeft() == 0)
        #expect(s.files.count == 4 && s.keeper.counts.kept == 4)
        for (conv, id, kind) in [("g1", "1", LocalMedia.Kind.photo), ("g1", Scene.cli(1), .photo), ("g1", "3", .video), ("g1", Scene.cli(3), .video), ("g1", "3", .videoThumb), ("7", "4", .file), ("g1", "77", .photo)] {
            #expect(inFolder(s, conv, id, kind), "\(conv) \(id) \(kind)")
        }
        #expect(content(s, "g1", "3", .videoThumb) == Scene.jpeg + Data("t".utf8) && content(s, "g1", "3", .video) == Scene.mp4)
        // Arranged by the message's date and side, not the file's.
        let month = MediaName.file(date: s.now.addingTimeInterval(-800 * 86400), mine: true, document: nil, hash: "", ext: "").month
        #expect(s.files.contains { $0.contains("/\(month)/") && $0.contains(" me ") && $0.hasSuffix(".mp4") })
        #expect(s.files.contains { $0.precomposedStringWithCanonicalMapping.contains("Hợp đồng") && $0.hasSuffix(".pdf") })
        // The originals are untouched, and a second time changes nothing.
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.base.appendingPathComponent("rescue").path).count == 5)
        let before = s.files
        await s.keeper.bringIn()
        #expect(s.files == before && s.keeper.lastCopy == .init(done: 0, total: 0, failed: 0, unlinked: 1))
    }

    @Test func aMessageThatIsGoneStillKeepsItsFile() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        s.sql("g1", "DELETE FROM message")
        try await s.on()
        await s.keeper.bringIn()
        #expect(s.files.count == 4 && inFolder(s, "g1", "1", .photo) && inFolder(s, "g1", Scene.cli(1), .photo))
    }

    @Test func aPreviewDoesNotCountAsItsVideo() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 3, type: 18)
        try await s.on()
        await s.keeper.pass()
        let store = try #require(try KeptMedia(url: s.base.appendingPathComponent("index/1.kept.sqlite"), account: "1", create: false))
        var item = try #require(store.waiting().first?.item)
        item.kind = .videoThumb
        store.markKept(item, .init(path: "a/b/c.jpg", size: 1, sha256: ""))
        #expect(store.counts().waiting == 1)
    }

    @Test func hiddenChatsAreNotBroughtIn() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        s.hidden = ["g1"]
        try await s.on()
        #expect(s.keeper.rescuedLeft() == 1)
        await s.keeper.bringIn()
        #expect(s.keeper.lastCopy?.total == 1)
        #expect(s.files.count == 1 && s.localMedia.file("g1", "1", .photo) != nil, "still shown from where it was rescued to")
        s.hidden = nil
        #expect(s.keeper.rescuedLeft() == 0)
        await s.keeper.bringIn()
        #expect(s.files.count == 1)
    }

    @Test func aChatHiddenMeanwhileIsNotBroughtIn() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s, extra: 20)
        try await s.on()
        let work = Task { await s.keeper.bringIn() }
        while (s.keeper.copying?.done ?? 0) < 2 { await Task.yield() }
        s.hidden = ["g1", "7"]
        await work.value
        #expect(s.files.count < 24)
    }

    @Test func bringingInCanBeCancelledAndContinued() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s, extra: 40)
        try await s.on()
        let work = Task { await s.keeper.bringIn() }
        while (s.keeper.copying?.done ?? 0) < 3 { await Task.yield() }
        s.keeper.cancelCopy()
        await work.value
        let kept = s.files.count
        #expect(kept >= 3 && kept < 44 && s.keeper.copying == nil && s.keeper.rescuedLeft() == 44 - kept, "\(kept) \(s.keeper.rescuedLeft())")
        #expect(inFolder(s, "7", "4", .file) || inFolder(s, "g1", "1", .photo) || kept > 0)
        await s.keeper.bringIn()
        #expect(s.files.count == 44 && s.keeper.rescuedLeft() == 0)
    }

    @Test func signingOutStopsBringingIn() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s, extra: 40)
        try await s.on()
        let work = Task { await s.keeper.bringIn() }
        while (s.keeper.copying?.done ?? 0) < 3 { await Task.yield() }
        s.keeper.clear()
        await work.value
        #expect(s.files.count < 44 && s.keeper.copying == nil && s.keeper.lastCopy == nil && s.keeper.counts == .init())
    }

    @Test func tooLittleSpaceIsSaidBeforeAnythingIsCopied() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        s.keeper.freeSpace = { _ in MediaFolder.reserve + 10 }
        await s.keeper.bringIn()
        #expect(s.files.isEmpty && s.keeper.copyProblem == .noSpace)
        let other = s.base.appendingPathComponent("other")
        await s.keeper.change(to: other)
        #expect(s.keeper.copyProblem == nil, "nothing is kept yet, so nothing needs space")
    }

    @Test func aRoundWaitsWhileFilesAreCopied() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s, extra: 20)
        try await s.on()
        let work = Task { await s.keeper.bringIn() }
        while (s.keeper.copying?.done ?? 0) < 2 { await Task.yield() }
        s.message("g1", 9); let file = try s.downloaded("g1", 9)
        await s.keeper.pass()
        await s.keeper.opened("g1", "9", .photo, file: file)
        #expect(s.localMedia.file("g1", "9", .photo) == nil)
        await work.value
        await s.keeper.pass()
        #expect(s.localMedia.file("g1", "9", .photo) != nil)
    }

    // MARK: Another folder

    private func snapshot(_ url: URL) -> [String: Data] {
        var all: [String: Data] = [:]
        for case let name as String in FileManager.default.enumerator(atPath: url.path) ?? .init() {
            if let data = FileManager.default.contents(atPath: url.path + "/" + name) { all[name] = data }
        }
        return all
    }

    @Test func theFolderCanBeChanged() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        let before = snapshot(s.folder), other = s.base.appendingPathComponent("Khác")
        await s.keeper.change(to: other)
        #expect(s.keeper.copyProblem == nil && s.keeper.lastCopy?.done == 4 && s.keeper.folder?.path == other.path && s.keeper.isOn)
        #expect(snapshot(s.folder) == before, "the old folder is left as it is")
        let now = snapshot(other).filter { !$0.key.hasSuffix(MediaFolder.markerName) }
        #expect(now == before.filter { !$0.key.hasSuffix(MediaFolder.markerName) })
        for (conv, id, kind) in [("g1", "1", LocalMedia.Kind.photo), ("g1", Scene.cli(3), .video), ("7", "4", .file)] { #expect(s.localMedia.file(conv, id, kind)?.path.precomposedStringWithCanonicalMapping.contains("/Khác/") == true) }
        func dates(_ url: URL) -> [String: Int] {
            snapshot(url).keys.filter { !$0.hasSuffix(MediaFolder.markerName) }.reduce(into: [:]) { all, name in
                all[name] = ((try? FileManager.default.attributesOfItem(atPath: url.path + "/" + name))?[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) }
            }
        }
        #expect(dates(other) == dates(s.folder) && dates(other).count == 4)
        // New media goes there, the dates stayed, and back again makes no duplicates.
        s.message("g1", 9); try s.downloaded("g1", 9)
        await s.keeper.pass()
        #expect(snapshot(other).count == before.count + 1 && snapshot(s.folder) == before)
        await s.keeper.change(to: s.folder)
        #expect(s.keeper.copyProblem == nil && inFolder(s, "g1", "9", .photo) && snapshot(s.folder).count == before.count + 1, "\(snapshot(s.folder).keys.sorted())")
        // And after a restart.
        s.keeper.clear(); s.keeper.use(account: "1")
        #expect(inFolder(s, "g1", "9", .photo) && inFolder(s, "g1", "1", .photo))
    }

    /// Opened just before a change of folder: never linked to a file that is not in the folder in use.
    @Test func mediaOpenedDuringAChangeIsNotLost() async throws {
        let s = try Scene(); defer { s.end() }
        s.message("g1", 1); try s.downloaded("g1", 1); s.message("g1", 2, type: 19)
        try await s.on()
        await s.keeper.pass()
        let doc = s.base.appendingPathComponent("opened.pdf"), other = s.base.appendingPathComponent("Khác")
        try Data("%PDF-1".utf8).write(to: doc)
        let opening = Task { await s.keeper.opened("g1", "2", .file, file: doc, name: "a.pdf") }
        await Task.yield()
        await s.keeper.change(to: other)
        await opening.value
        #expect(s.keeper.folder?.path == other.path)
        let present = snapshot(other).keys.filter { !$0.hasSuffix(MediaFolder.markerName) }.count
        #expect(s.keeper.counts.kept == present, "\(s.keeper.counts) \(present)")
        if let file = s.localMedia.file("g1", "2", .file) { #expect(file.path.precomposedStringWithCanonicalMapping.contains("/Khác/")) }
    }

    @Test func aChangeThatIsCancelledKeepsTheOldFolder() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s, extra: 40)
        try await s.on()
        await s.keeper.bringIn()
        let other = s.base.appendingPathComponent("other")
        let work = Task { await s.keeper.change(to: other) }
        while (s.keeper.copying?.done ?? 0) < 3 { await Task.yield() }
        s.keeper.cancelCopy()
        await work.value
        #expect(s.keeper.folder?.path == s.folder.path && inFolder(s, "g1", "1", .photo) && s.keeper.isOn)
        let part = snapshot(other).count
        #expect(part > 1 && part < 45)
        s.keeper.clear(); s.keeper.use(account: "1")
        #expect(s.keeper.folder?.path == s.folder.path)
        await s.keeper.change(to: other)
        #expect(snapshot(other).count == 45 && s.keeper.folder?.path == other.path)
    }

    @Test func aChangeIsRefusedWhereItWouldLoseOrMixFiles() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        let used = s.base.appendingPathComponent("used")
        try FileManager.default.createDirectory(at: used, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: used.appendingPathComponent("mine.txt"))
        await s.keeper.change(to: used)
        #expect(s.keeper.copyProblem == .notEmpty && snapshot(used).count == 1)
        let foreign = s.base.appendingPathComponent("foreign")
        _ = try MediaFolder.create(at: foreign, account: "2")
        await s.keeper.change(to: foreign)
        #expect(s.keeper.copyProblem == .notOurs && snapshot(foreign).count == 1)
        // Inside the old one it would be copied into itself.
        let inside = s.folder.appendingPathComponent("inside")
        await s.keeper.change(to: inside)
        #expect(s.keeper.copyProblem == .notOurs && !FileManager.default.fileExists(atPath: inside.path))
        s.keeper.freeSpace = { _ in MediaFolder.reserve + 10 }
        let small = s.base.appendingPathComponent("small")
        await s.keeper.change(to: small)
        #expect(s.keeper.copyProblem == .noSpace && !FileManager.default.fileExists(atPath: small.path), "refused before anything is made there")
        #expect(s.keeper.folder?.path == s.folder.path && inFolder(s, "g1", "1", .photo))
    }

    @Test func aChangeNeedsTheOldFolder() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        try FileManager.default.moveItem(at: s.folder, to: s.base.appendingPathComponent("away"))
        let other = s.base.appendingPathComponent("other")
        await s.keeper.change(to: other)
        #expect(s.keeper.copyProblem == .missing && s.keeper.folder?.path == s.folder.path && !FileManager.default.fileExists(atPath: other.path))
    }

    /// What cannot be copied (a damaged disk, data only in the cloud) must not be left behind unsaid.
    @Test func aChangeThatCannotCopyEverythingDoesNotSwitch() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        let file = try #require(s.localMedia.file("g1", "1", .photo))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        await s.keeper.change(to: s.base.appendingPathComponent("other"))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(s.keeper.folder?.path == s.folder.path && s.keeper.lastCopy?.failed == 1 && s.keeper.copyProblem == .incomplete)
        // A file the user deleted from the folder holds nothing up.
        try FileManager.default.removeItem(at: file)
        await s.keeper.change(to: s.base.appendingPathComponent("other"))
        #expect(s.keeper.copyProblem == nil && s.keeper.folder?.lastPathComponent == "other")
    }

    @Test func aMovedFolderIsOnlySwitchedTo() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        let moved = s.base.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: s.folder, to: moved)
        let same = await (s.keeper.isSameFolder(moved), s.keeper.isSameFolder(s.base))
        #expect(same.0 && !same.1)
        let other = s.base.appendingPathComponent("other")
        _ = try MediaFolder.create(at: other, account: "1")
        let another = await s.keeper.isSameFolder(other)
        #expect(!another, "this account's, but another one")
    }

    /// Calls `body` whenever the progress is about to change.
    private func watch(_ s: Scene, _ body: @escaping @MainActor (MediaKeeper.Copy) -> Void) {
        withObservationTracking { _ = s.keeper.copying } onChange: { [self] in
            MainActor.assumeIsolated {
                if let copy = s.keeper.copying { body(copy) }
                watch(s, body)
            }
        }
    }

    @Test func stoppedAtTheLastFileItDoesNotSwitch() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        watch(s) { if $0.total == 4, $0.done == 3 { s.keeper.cancelCopy() } }
        await s.keeper.change(to: s.base.appendingPathComponent("other"))
        #expect(s.keeper.lastCopy?.done == 4 && s.keeper.folder?.path == s.folder.path && inFolder(s, "g1", "1", .photo))
    }

    @Test func aLinkInTheFolderIsNotFollowedWhenItIsCopied() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        let chat = try #require(try FileManager.default.contentsOfDirectory(atPath: s.folder.path).first { $0.precomposedStringWithCanonicalMapping == "Gia đình" })
        let away = s.base.appendingPathComponent("away"), dir = s.folder.appendingPathComponent(chat)
        try FileManager.default.moveItem(at: dir, to: away)
        try FileManager.default.createSymbolicLink(at: dir, withDestinationURL: away)
        let other = s.base.appendingPathComponent("other")
        await s.keeper.change(to: other)
        #expect(s.keeper.copyProblem == .incomplete && s.keeper.lastCopy?.failed == 3 && snapshot(other).count == 2 && s.keeper.folder?.path == s.folder.path)
    }

    /// The name is taken there by something else: the file gets another name, and is still found.
    @Test func aNameTakenInTheNewFolderIsFollowed() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        try await s.on()
        await s.keeper.bringIn()
        let file = try #require(s.localMedia.file("g1", "1", .photo)), path = file.pathComponents.suffix(3)
        let other = s.base.appendingPathComponent("other")
        _ = try MediaFolder.create(at: other, account: "1")
        let there = other.appendingPathComponent(path.joined(separator: "/"))
        try FileManager.default.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("someone's".utf8).write(to: there)
        await s.keeper.change(to: other)
        #expect(s.keeper.copyProblem == nil && content(s, "g1", "1", .photo) == Scene.jpeg + Data("a".utf8) && content(s, "g1", Scene.cli(1), .photo) == Scene.jpeg + Data("a".utf8))
        #expect(try Data(contentsOf: there) == Data("someone's".utf8))
        s.keeper.clear(); s.keeper.use(account: "1")
        #expect(content(s, "g1", "1", .photo) == Scene.jpeg + Data("a".utf8))
    }

    @Test func copyingWaitsForTheRoundUnderWay() async throws {
        let s = try Scene(); defer { s.end() }
        try await rescued(s)
        for id in 200...230 { s.message("g1", id); try s.downloaded("g1", id) }
        try await s.on()
        let round = Task { await s.keeper.pass() }
        while s.keeper.status != .working { await Task.yield() }
        var mixed = false
        watch(s) { if $0.total > 0, s.keeper.status == .working { mixed = true } }
        await s.keeper.bringIn()
        await round.value
        #expect(!mixed && s.keeper.lastCopy?.done == 4 && s.files.count == 35, "\(s.files.count)")
    }

    private func permissions(_ root: URL, _ mode: Int) {
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])! where url.hasDirectoryPath {
            try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
    }

    @Test func aFolderThatGoesAwayEndsTheCopy() async throws {
        for gone in [true, false] {
            let s = try Scene(); defer { s.end() }
            try await rescued(s, extra: 40)
            try await s.on()
            watch(s) { copy in
                guard copy.done == 3 else { return }
                if gone { try? FileManager.default.moveItem(at: s.folder, to: s.base.appendingPathComponent("away")) } else {
                    permissions(s.folder, 0o555)
                }
            }
            await s.keeper.bringIn()
            #expect(s.keeper.copyProblem == (gone ? .missing : .refused) && s.keeper.lastCopy?.failed == 0 && (s.keeper.lastCopy?.done ?? 99) < 10, "\(String(describing: s.keeper.lastCopy))")
            permissions(s.base, 0o755)
        }
    }

    @Test func noChatIdLeadsOutOfTheMessageFolder() throws {
        let s = try Scene(); defer { s.end() }
        s.message("x", 1)
        try FileManager.default.moveItem(at: s.messages.appendingPathComponent("x.db"), to: s.messages.deletingLastPathComponent().appendingPathComponent("x.db"))
        #expect(ZaloMedia.all(messages: s.messages, conv: "../x", account: "1").isEmpty)
    }
}

/// What Zalo's client did not download is asked for, gently. The clock and the fetching are made up.
@Suite(.serialized) @MainActor struct MediaKeeperFetchTests {
    @MainActor private final class World {
        let s: Scene
        var now: Date
        var asked: [String] = [], pauses: [TimeInterval] = []
        var answer: (MediaItem) -> MediaKeeper.Fetched = { _ in .unavailable("x") }
        var busy = false
        init() throws {
            s = try Scene()
            now = s.now
            s.keeper.surroundings.now = { [unowned self] in now }
            s.keeper.surroundings.sleep = { [unowned self] in pauses.append($0); now += $0 }
            s.keeper.surroundings.isBusy = { [unowned self] in busy }
            s.keeper.surroundings.fetch = { [unowned self] item in asked.append(item.msgId); return answer(item) }
        }
        /// A photo as the official downloader would have saved it.
        func photo(_ id: String) -> MediaKeeper.Fetched {
            let url = s.base.appendingPathComponent("fetched-\(id)")
            try? (Scene.jpeg + Data(id.utf8)).write(to: url)
            return .file(url, name: nil)
        }
        /// Waits long enough for items to be asked for.
        func later(_ seconds: TimeInterval = 301) async { now += seconds; await s.keeper.pass() }
    }

    @Test func whatIsMissingIsFetchedAfterAFewMinutesNewestFirst() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { w.photo($0.msgId) }
        w.s.message("g1", 1, age: 3000); w.s.message("7", 2, age: 1000); w.s.message("g1", 3, age: 2000)
        try await w.s.on()
        await w.s.keeper.pass()
        #expect(w.asked.isEmpty, "Zalo's client gets time to do it")
        await w.later(200)
        #expect(w.asked.isEmpty)
        await w.later(101)
        #expect(w.asked == ["2", "3", "1"] && w.s.keeper.counts == .init(kept: 3) && w.s.keeper.status == .idle, "\(w.asked)")
        #expect(w.s.localMedia.file("g1", "1", .photo) != nil)
        // One at a time, with a pause before each but the first.
        #expect(w.pauses.count == 2 && w.pauses.allSatisfy { (3...8).contains($0) }, "\(w.pauses)")
        await w.later()
        #expect(w.asked.count == 3, "nothing twice")
    }

    @Test func nothingIsFetchedWhileItIsOff() async throws {
        let w = try World(); defer { w.s.end() }
        w.s.message("g1", 1)
        try await w.s.on()
        await w.s.keeper.pass()
        w.s.keeper.turnOff()
        await w.later()
        #expect(w.asked.isEmpty)
    }

    @Test func whatIsHereIsNotFetched() async throws {
        let w = try World(); defer { w.s.end() }
        w.s.message("g1", 1)
        try await w.s.on()
        await w.s.keeper.pass()
        try w.s.downloaded("g1", 1)
        await w.later()
        #expect(w.asked.isEmpty && w.s.keeper.counts == .init(kept: 1))
    }

    @Test func whatFailedInAChatThatIsHiddenNowLeavesNoTrace() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { _ in .expired }
        w.s.message("7", 1)
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.s.keeper.counts == .init(expired: 1))
        w.s.hidden = ["7"]
        await w.s.keeper.pass()
        #expect(w.s.keeper.counts == .init(), "\(w.s.keeper.counts)")
    }

    @Test func expiredItemsAreNotAskedForAgain() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { _ in .expired }
        w.s.message("g1", 1)
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.s.keeper.counts == .init(expired: 1) && w.asked == ["1"])
        for _ in 0..<5 { await w.later(90000) }
        #expect(w.asked == ["1"])
    }

    @Test func otherFailuresAreTriedThreeTimesWithTimeBetween() async throws {
        let w = try World(); defer { w.s.end() }
        w.s.message("g1", 1)
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.asked.count == 1)
        await w.later(1800)
        #expect(w.asked.count == 1, "not every round")
        await w.later(1801)
        #expect(w.asked.count == 2 && w.s.keeper.counts == .init(waiting: 1))
        await w.later(3600)
        #expect(w.asked.count == 2, "longer the second time")
        await w.later(3601)
        #expect(w.asked.count == 3 && w.s.keeper.counts == .init(failed: 1))
        let failed = w.now
        await w.later(90000)
        #expect(w.asked.count == 3)
        w.now = failed
        // By hand it starts over, at once.
        w.answer = { w.photo($0.msgId) }
        w.s.keeper.retryFailed()
        await w.s.keeper.pass()
        #expect(w.asked.count == 4 && w.s.keeper.counts == .init(kept: 1))
    }

    @Test func aRefusalStopsFetchingLongerEachTime() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { _ in .pushedBack("http-429") }
        for id in 1...5 { w.s.message("g1", id) }
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.asked.count == 1, "the others are not asked for")
        #expect(w.s.keeper.counts == .init(waiting: 5), "and it is not counted against the item")
        var hours = 1.0
        for _ in 0..<7 {
            let before = w.asked.count
            await w.later(hours * 3600 - 10)
            #expect(w.asked.count == before, "\(hours) h")
            await w.later(11)
            #expect(w.asked.count == before + 1, "\(hours) h over")
            hours = min(24, hours * 2)
        }
        // A restart does not shorten it.
        let before = w.asked.count
        w.s.keeper.clear(); w.s.keeper.use(account: "1")
        await w.later(3600)
        #expect(w.asked.count == before)
        // Once it works again, the next refusal starts at an hour.
        w.answer = { w.photo($0.msgId) }
        await w.later(24 * 3600)
        #expect(w.s.keeper.counts == .init(kept: 5))
        w.answer = { _ in .pushedBack("http-429") }
        w.s.message("g1", 9, age: 0)
        await w.s.keeper.pass(); await w.later()
        let refused = w.asked.count
        await w.later(3590)
        #expect(w.asked.count == refused)
        await w.later(11)
        #expect(w.asked.count == refused + 1)
    }

    @Test func thereIsADailyLimit() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { w.photo($0.msgId) }
        for id in 1...310 { w.s.message("g1", id, age: Double(id)) }
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.asked.count == 300 && w.s.keeper.counts == .init(kept: 300, waiting: 10))
        w.s.keeper.clear(); w.s.keeper.use(account: "1")
        await w.later(3600)
        #expect(w.asked.count == 300, "a restart does not start it over")
        await w.later(24 * 3600)
        #expect(w.asked.count == 310 && w.s.keeper.counts == .init(kept: 310))
    }

    @Test func callsAndSyncsComeFirst() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { w.photo($0.msgId) }
        for id in 1...3 { w.s.message("g1", id) }
        w.busy = true
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.asked.isEmpty && w.s.keeper.counts == .init(waiting: 3))
        // One that starts meanwhile, too.
        w.busy = false
        w.answer = { w.busy = true; return w.photo($0.msgId) }
        await w.later()
        #expect(w.asked.count == 1)
        w.busy = false
        // Or during the pause before the next.
        w.answer = { w.photo($0.msgId) }
        w.s.keeper.surroundings.sleep = { _ in w.busy = true }
        await w.later()
        #expect(w.asked.count == 2)
        w.busy = false
        await w.later()
        #expect(w.asked.count == 3)
    }

    @Test func offlineCountsAgainstNothing() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { _ in .offline }
        for id in 1...3 { w.s.message("g1", id) }
        try await w.s.on()
        await w.s.keeper.pass()
        for _ in 0..<6 { await w.later() }
        #expect(w.asked.count == 6 && w.s.keeper.counts == .init(waiting: 3), "one attempt a round")
        w.answer = { w.photo($0.msgId) }
        await w.later()
        #expect(w.s.keeper.counts == .init(kept: 3))
    }

    @Test func aMissingDownloaderIsShown() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { _ in .notWorking }
        w.s.message("g1", 1); w.s.message("g1", 2); try w.s.downloaded("g1", 2)
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.s.keeper.status == .paused(.noDownloader) && w.s.keeper.counts == .init(kept: 1, waiting: 1), "what is here is kept all the same")
        #expect(MediaSettings.text(w.s.keeper.status) != nil)
        w.answer = { w.photo($0.msgId) }
        await w.later()
        #expect(w.s.keeper.status == .idle && w.s.keeper.counts == .init(kept: 2))
    }

    // MARK: Hidden chats, accounts

    @Test func hiddenChatsAreNotAskedFor() async throws {
        let w = try World(); defer { w.s.end() }
        w.answer = { w.photo($0.msgId) }
        w.s.message("g1", 1, age: 10); w.s.message("7", 2, age: 20)
        try await w.s.on()
        await w.s.keeper.pass()
        // Hidden while the other is fetched.
        w.answer = { w.s.hidden = ["7"]; return w.photo($0.msgId) }
        await w.later()
        #expect(w.asked == ["1"] && w.s.files.count == 1)
    }

    @Test func aChatHiddenDuringItsFetchIsNotWritten() async throws {
        let w = try World(); defer { w.s.end() }
        w.s.message("7", 1)
        try await w.s.on()
        await w.s.keeper.pass()
        w.answer = { w.s.hidden = ["7"]; return w.photo($0.msgId) }
        await w.later()
        #expect(w.asked == ["1"] && w.s.files.isEmpty)
        // Nor is it remembered as failed.
        await w.later()
        #expect(w.s.keeper.counts == .init())
    }

    @Test func signingOutDuringAFetchStopsIt() async throws {
        let w = try World(); defer { w.s.end() }
        for id in 1...5 { w.s.message("g1", id) }
        try await w.s.on()
        await w.s.keeper.pass()
        w.answer = { w.s.keeper.clear(); return w.photo($0.msgId) }
        await w.later()
        #expect(w.asked.count == 1 && w.s.files.isEmpty)
        w.s.keeper.use(account: "1")
        #expect(w.s.keeper.counts == .init(waiting: 5))
        // Nor does the answer of the old account's fetch count against its item.
        w.answer = { _ in w.s.keeper.clear(); return .unavailable("gone") }
        await w.s.keeper.pass()
        w.s.keeper.use(account: "1")
        let before = w.asked.count
        w.answer = { w.photo($0.msgId) }
        await w.s.keeper.pass()
        #expect(w.asked.count == before + 5 && w.s.keeper.counts == .init(kept: 5))
    }

    @Test func copyingDoesNotWaitForFetching() async throws {
        let w = try World(); defer { w.s.end() }
        for id in 1...50 { w.s.message("g1", id) }
        try await w.s.on()
        await w.s.keeper.pass()
        var copy: Task<Void, Never>?
        w.answer = { if copy == nil { copy = Task { await w.s.keeper.bringIn() } }; return w.photo($0.msgId) }
        await w.later()
        await copy?.value
        #expect(w.asked.count < 10, "\(w.asked.count)")
    }

    @Test func whatWasFetchedIsCheckedLikeAnythingElse() async throws {
        let w = try World(); defer { w.s.end() }
        let page = w.s.base.appendingPathComponent("page")
        try Data("<html>".utf8).write(to: page)
        w.answer = { _ in .file(page, name: nil) }
        w.s.message("g1", 1)
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.s.files.isEmpty && w.s.keeper.counts == .init(waiting: 1))
        await w.later(4000); await w.later(9000)
        #expect(w.asked.count == 3 && w.s.keeper.counts == .init(failed: 1))
    }

    @Test func aFetchedDocumentHasItsName() async throws {
        let w = try World(); defer { w.s.end() }
        let file = w.s.base.appendingPathComponent("cache-0123")
        try Data("%PDF".utf8).write(to: file)
        w.answer = { _ in .file(file, name: "Hợp đồng.pdf") }
        w.s.message("g1", 1, type: 19)
        try await w.s.on()
        await w.s.keeper.pass(); await w.later()
        #expect(w.s.files.count == 1 && w.s.files[0].precomposedStringWithCanonicalMapping.contains("Hợp đồng") && w.s.files[0].hasSuffix(".pdf"))
    }

    /// The index made before fetching existed.
    @Test func anOlderIndexIsTakenOver() async throws {
        let w = try World(); defer { w.s.end() }
        w.s.keeper.clear()
        let dir = w.s.base.appendingPathComponent("index")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try MediaFolder.create(at: w.s.folder, account: "1")
        let id = try MediaFolder.open(at: w.s.folder, account: "1").marker.id
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("1.kept.sqlite").path, &db)
        #expect(sqlite3_exec(db, """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE media(conv TEXT, id TEXT, kind TEXT, path TEXT, size INTEGER, sha256 TEXT, PRIMARY KEY(conv, id, kind)) WITHOUT ROWID;
            CREATE TABLE items(conv TEXT, msg TEXT, cli TEXT, kind TEXT, date REAL, mine INTEGER, state TEXT, tries INTEGER DEFAULT 0, reason TEXT, seen REAL, PRIMARY KEY(conv, msg)) WITHOUT ROWID;
            CREATE TABLE chats(conv TEXT PRIMARY KEY, folder TEXT UNIQUE);
            INSERT INTO meta VALUES('version','1'),('account','1'),('on','1'),('folder','\(w.s.folder.path)'),('folderId','\(id)');
            INSERT INTO items VALUES('g1','1','\(Scene.cli(1))','photo',\(w.s.now.timeIntervalSince1970 - 100),0,'waiting',0,NULL,\(w.s.now.timeIntervalSince1970 - 9000));
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        w.answer = { w.photo($0.msgId) }
        w.s.keeper.use(account: "1")
        #expect(w.s.keeper.counts == .init(waiting: 1))
        await w.s.keeper.pass()
        #expect(w.asked == ["1"] && w.s.keeper.counts == .init(kept: 1))
    }

    /// What the app itself calls busy. Zalo's call helper runs from the start, call or not.
    @Test func theRunningCallHelperIsNotACall() {
        let engine = ZaloEngine()
        func busy() -> Bool { engine.mediaKeeper.surroundings.isBusy() }
        #expect(!busy())
        engine.call.nativeRunning = true
        #expect(!busy(), "seen live: fetching never started")
        engine.call.busy = true
        #expect(busy())
        engine.call.busy = false
        engine.call.incoming = .init(name: "An", avatar: nil, group: false)
        #expect(busy())
        engine.call.incoming = nil
        for phase in [MessageTransferState.Phase.waitingForPhone, .transferring] {
            engine.transfer = MessageTransferState(phase: phase, syncedConversations: 0)
            #expect(busy())
        }
        engine.transfer = MessageTransferState(phase: .finished, syncedConversations: 0)
        #expect(!busy())
    }

    @Test func answersOfTheAdapter() {
        func fetched(_ json: [String: Any]?) -> MediaKeeper.Fetched { MediaKeeper.Fetched(json: json) }
        #expect(fetched(["state": "ok", "path": "/a/b"]) == .file(URL(fileURLWithPath: "/a/b"), name: nil))
        #expect(fetched(["state": "ok", "path": "b"]) == .unavailable("no-path"))
        #expect(fetched(["state": "expired"]) == .expired)
        for reason in ["http-401", "http-403", "http-429"] { #expect(fetched(["state": "unavailable", "reason": reason]) == .pushedBack(reason)) }
        for reason in ["modules", "not-ready"] { #expect(fetched(["state": "unavailable", "reason": reason]) == .notWorking) }
        #expect(fetched(["state": "unavailable", "reason": "offline"]) == .offline)
        #expect(fetched(["state": "unavailable", "reason": "http-404"]) == .unavailable("http-404"))
        #expect(fetched(nil) == .notWorking)
        // A reason goes to the log: only what the adapter is known to say.
        #expect(fetched(["state": "unavailable", "reason": "https://x/secret"]) == .unavailable("other"))
    }
}

/// Files whose data a cloud app has removed from the Mac come back when they are read, or never.
@Suite(.serialized) @MainActor struct StreamedMediaTests {
    @Test func aFileThatDoesNotComeIsGivenUpOnAndLeftOutForAWhile() async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("olaz-streamed-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base); MediaLoader.localMediaRoots = []; LocalMedia.forgetUnavailable() }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let stuck = base.appendingPathComponent("stuck.jpg"), fine = base.appendingPathComponent("fine.jpg")
        #expect(mkfifo(stuck.path, 0o644) == 0)         // reading it waits for a writer that never comes
        try Data("x".utf8).write(to: fine)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        MediaLoader.localMediaRoots = [String(cString: realpath(base.path, &buffer))]
        let began = Date.now
        await #expect(throws: (any Error).self) { try await MediaLoader.readLocal(stuck, limit: 0.3) }
        #expect(Date.now.timeIntervalSince(began) < 3)
        #expect(try await MediaLoader.readLocal(fine, limit: 5) == Data("x".utf8))
        // The official client is asked instead, for a while.
        #expect(LocalMedia.isUnavailable(stuck) && !LocalMedia.isUnavailable(fine))
        #expect(!LocalMedia.isUnavailable(stuck, now: .now.addingTimeInterval(120)))
        // The way the app reads it, and not through a link.
        MediaLoader.localLimit = 0.3
        defer { MediaLoader.localLimit = 15 }
        LocalMedia.forgetUnavailable()
        await #expect(throws: (any Error).self) { try await MediaLoader.shared.data(for: stuck) }
        #expect(LocalMedia.isUnavailable(stuck))
        let link = base.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fine)
        await #expect(throws: (any Error).self) { try await MediaLoader.readLocal(link, limit: 5) }
        // Ends the read that waits.
        let fd = open(stuck.path, O_WRONLY | O_NONBLOCK); if fd >= 0 { close(fd) }
    }

    @Test func anUnavailableFileIsNotOffered() async throws {
        let s = try Scene(); defer { s.end(); LocalMedia.forgetUnavailable() }
        s.message("g1", 1); try s.downloaded("g1", 1)
        try await s.on()
        await s.keeper.pass()
        let file = try #require(s.localMedia.file("g1", "1", .photo))
        LocalMedia.noteUnavailable(file)
        #expect(s.localMedia.file("g1", "1", .photo) == nil)
        LocalMedia.forgetUnavailable()
        #expect(s.localMedia.file("g1", "1", .photo) != nil)
    }
}

@Suite struct MediaPlaceTests {
    @Test func theSuggestionIsGoogleDriveOrDocuments() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("olaz-home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(MediaPlace.suggested(home: home).path == home.path + "/Documents/Zalo")
        let drive = home.appendingPathComponent("Library/CloudStorage/GoogleDrive-a@b.c")
        for name in [".shortcuts", "Drive của tôi"] { try FileManager.default.createDirectory(at: drive.appendingPathComponent(name), withIntermediateDirectories: true) }
        let nextcloud = home.appendingPathComponent("Library/CloudStorage/Nextcloud-x")
        try FileManager.default.createDirectory(at: nextcloud, withIntermediateDirectories: true)
        #expect(MediaPlace.suggested(home: home).path.precomposedStringWithCanonicalMapping == drive.path + "/Drive của tôi/Zalo")
        try FileManager.default.removeItem(at: drive)
        #expect(MediaPlace.suggested(home: home).path == nextcloud.path + "/Zalo", "Nextcloud when there is no Google Drive")
        #expect(MediaPlace.cloud(drive.appendingPathComponent("x"), home: home) == "Google Drive")
        #expect(MediaPlace.cloud(home.appendingPathComponent("Library/CloudStorage/Nextcloud-x/y"), home: home) == "Nextcloud")
        #expect(MediaPlace.cloud(home.appendingPathComponent("Pictures/Zalo"), home: home) == nil)
    }

    /// Every reason keeping stops is said, and nothing is said while it works.
    @Test @MainActor func everyStopIsExplained() {
        for pause in MediaKeeper.Pause.allCases { #expect(MediaSettings.text(.paused(pause))?.isEmpty == false, "\(pause)") }
        for problem in MediaKeeper.CopyProblem.allCases { #expect(MediaSettings.text(problem)?.isEmpty == false, "\(problem)") }
        for status in [MediaKeeper.Status.off, .idle, .working] { #expect(MediaSettings.text(status) == nil) }
        #expect(MediaSettings.text(nil as MediaKeeper.CopyProblem?) == nil)
    }
}
