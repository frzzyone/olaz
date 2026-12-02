import Foundation
import SQLite3

/// A message that holds media, as Zalo's message database lists it. No content.
struct MediaItem: Hashable, Sendable {
    var conv: String
    var msgId: String
    var cliMsgId: String
    var kind: LocalMedia.Kind
    var date: Date
    var mine: Bool
    /// The ids the app may know the message by (own messages: client id, others: server id).
    var ids: [String] { Array(Set([msgId, cliMsgId] + formerIds).filter { !$0.isEmpty && $0 != "0" }) }
    /// Ids the rescued index has it under that its message does not have any more.
    var formerIds: [String] = []
}

/// What is kept for one account: `local-media/<user id>.kept.sqlite`, beside the read-only index of rescued media, which is
/// never changed. Used from one task at a time; the lock only guards against mistakes.
final class KeptMedia: @unchecked Sendable {
    enum State: String, Sendable { case waiting, kept, expired, failed }
    struct Counts: Equatable, Sendable { var kept = 0, waiting = 0, expired = 0, failed = 0 }
    struct Folder: Equatable, Sendable { var path: String; var id: String }
    enum Problem: Error { case damaged, foreign }

    private var db: OpaquePointer?
    private let lock = NSLock()
    static let maxTries = 3

    /// `create`: only turning the feature on may make the file.
    init?(url: URL, account: String, create: Bool) throws {
        guard create || FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw Problem.damaged }
        sqlite3_busy_timeout(db, 2000)
        for sql in ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=FULL",
                    "CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT)",
                    "CREATE TABLE IF NOT EXISTS media(conv TEXT, id TEXT, kind TEXT, path TEXT, size INTEGER, sha256 TEXT, PRIMARY KEY(conv, id, kind)) WITHOUT ROWID",
                    "CREATE TABLE IF NOT EXISTS items(conv TEXT, msg TEXT, cli TEXT, kind TEXT, date REAL, mine INTEGER, state TEXT, tries INTEGER DEFAULT 0, reason TEXT, seen REAL, PRIMARY KEY(conv, msg)) WITHOUT ROWID",
                    "CREATE INDEX IF NOT EXISTS media_path ON media(path)",
                    "CREATE TABLE IF NOT EXISTS chats(conv TEXT PRIMARY KEY, folder TEXT UNIQUE)"] {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Problem.damaged }
        }
        // Made before fetching existed: fails, unnoticed, where the column is there.
        sqlite3_exec(db, "ALTER TABLE items ADD COLUMN next REAL DEFAULT 0", nil, nil, nil)
        if let version = meta("version") {
            guard version == "1", meta("account") == account else { throw Problem.foreign }
        } else {
            set("version", "1"); set("account", account)
        }
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: Choices

    var isOn: Bool { get { meta("on") == "1" } set { set("on", newValue ? "1" : "0") } }
    var folder: Folder? {
        get { meta("folder").flatMap { path in meta("folderId").map { Folder(path: path, id: $0) } } }
        set { transaction { set("folder", newValue?.path); set("folderId", newValue?.id) } }
    }

    // MARK: Fetching

    /// No fetch before this, since the server pushed back; doubles each time, up to a day.
    private(set) var pausedUntil: Date {
        get { Date(timeIntervalSince1970: meta("pausedUntil").flatMap(Double.init) ?? 0) }
        set { set("pausedUntil", String(newValue.timeIntervalSince1970)) }
    }

    func pushedBack(now: Date) {
        let pause = min(86400, max(3600, (meta("pause").flatMap(Double.init) ?? 0) * 2))
        transaction { set("pause", String(pause)); pausedUntil = now.addingTimeInterval(pause) }
    }

    func fetchWorked() { if meta("pause") != nil { set("pause", nil) } }

    /// Fetches of the last 24 hours, counted from the first of them.
    func fetches(now: Date) -> Int {
        guard let start = meta("dayStart").flatMap(Double.init), now.timeIntervalSince1970 - start < 86400 else { return 0 }
        return meta("dayCount").flatMap { Int($0) } ?? 0
    }

    func countFetch(now: Date) {
        let count = fetches(now: now)
        transaction {
            if count == 0 { set("dayStart", String(now.timeIntervalSince1970)) }
            set("dayCount", String(count + 1))
        }
    }

    /// What may be asked for now: not seen a moment ago, and not tried a moment ago.
    func due(now: Date, grace: TimeInterval) -> [MediaItem] {
        items("state = 'waiting' AND seen <= \(now.timeIntervalSince1970 - grace) AND next <= \(now.timeIntervalSince1970)").map(\.item)
    }

    // MARK: Items

    /// Adds what is not known yet. An item whose media is kept already (it was opened) counts as kept.
    func add(_ items: [MediaItem], now: Date = .now) {
        transaction {
            for item in items {
                let kept = item.ids.contains { path(item.conv, $0, item.kind) != nil }
                run("INSERT OR IGNORE INTO items(conv, msg, cli, kind, date, mine, state, seen) VALUES(?,?,?,?,?,?,?,?)",
                    [item.conv, item.msgId, item.cliMsgId, item.kind.rawValue, item.date.timeIntervalSince1970, item.mine ? 1 : 0,
                     (kept ? State.kept : .waiting).rawValue, now.timeIntervalSince1970])
            }
        }
    }

    /// What waits, newest first, with the time it was first seen.
    func waiting() -> [(item: MediaItem, seen: Date, tries: Int)] { items("state = 'waiting'") }

    private func items(_ condition: String) -> [(item: MediaItem, seen: Date, tries: Int)] {
        rows("SELECT conv, msg, cli, kind, date, mine, seen, tries FROM items WHERE \(condition) ORDER BY date DESC").compactMap { r in
            guard let kind = LocalMedia.Kind(rawValue: r[3]), let date = Double(r[4]), let seen = Double(r[6]) else { return nil }
            return (MediaItem(conv: r[0], msgId: r[1], cliMsgId: r[2], kind: kind, date: Date(timeIntervalSince1970: date), mine: r[5] == "1"),
                    Date(timeIntervalSince1970: seen), Int(r[7]) ?? 0)
        }
    }

    func markKept(_ item: MediaItem, _ kept: MediaFolder.Kept) {
        transaction {
            for id in item.ids { link(item.conv, id, item.kind, kept) }
        }
    }

    /// A file that is kept for a message known by one id only (it was opened).
    func link(_ conv: String, _ id: String, _ kind: LocalMedia.Kind, _ kept: MediaFolder.Kept) {
        run("INSERT OR REPLACE INTO media(conv, id, kind, path, size, sha256) VALUES(?,?,?,?,?,?)", [conv, id, kind.rawValue, kept.path, kept.size, kept.sha256])
        run("UPDATE items SET state = 'kept', reason = NULL WHERE conv = ? AND (msg = ? OR cli = ?) AND kind = ?", [conv, id, id, kind.rawValue])
    }

    func mark(_ item: MediaItem, expired reason: String) {
        run("UPDATE items SET state = 'expired', reason = ? WHERE conv = ? AND msg = ?", [reason, item.conv, item.msgId])
    }

    /// Failed for good after three tries; asked for again after an hour, then after two.
    func mark(_ item: MediaItem, failed reason: String, now: Date = .now) {
        run("UPDATE items SET next = \(now.timeIntervalSince1970) + 3600 * (tries + 1), tries = tries + 1, reason = ?, state = CASE WHEN tries + 1 >= ? THEN 'failed' ELSE 'waiting' END WHERE conv = ? AND msg = ?",
            [reason, Self.maxTries, item.conv, item.msgId])
    }

    func retryFailed() { run("UPDATE items SET state = 'waiting', tries = 0, next = 0 WHERE state = 'failed'", []) }

    /// An item that must leave no trace (its chat is hidden now).
    func forgetWaiting(conv: String) { run("DELETE FROM items WHERE conv = ? AND state <> 'kept'", [conv]) }

    /// Chats with items that are not kept.
    func unsettledChats() -> [String] { rows("SELECT DISTINCT conv FROM items WHERE state <> 'kept'").compactMap(\.first) }

    func hasChatFolder(_ conv: String) -> Bool { !rows("SELECT 1 FROM chats WHERE conv = ?", [conv]).isEmpty }

    func counts() -> Counts {
        var c = Counts()
        c.kept = rows("SELECT COUNT(DISTINCT path) FROM media").first.flatMap { $0.first }.flatMap { Int($0) } ?? 0
        for r in rows("SELECT state, COUNT(*) FROM items WHERE state <> 'kept' GROUP BY state") {
            switch State(rawValue: r[0]) {
            case .waiting: c.waiting = Int(r[1]) ?? 0
            case .expired: c.expired = Int(r[1]) ?? 0
            case .failed: c.failed = Int(r[1]) ?? 0
            case .kept, nil: break
            }
        }
        return c
    }

    // MARK: Files

    func path(_ conv: String, _ id: String, _ kind: LocalMedia.Kind) -> String? {
        rows("SELECT path FROM media WHERE conv = ? AND id = ? AND kind = ?", [conv, id, kind.rawValue]).first?.first
    }

    func paths() -> [String: String] {
        var all: [String: String] = [:]
        for r in rows("SELECT conv, id, kind, path FROM media") { all[LocalMedia.key(r[0], r[1], r[2])] = r[3] }
        return all
    }

    /// The same files in another folder; `moved` holds those that have another name there.
    func switchFolder(to folder: Folder, moved: [String: String]) {
        transaction {
            for (old, new) in moved where old != new { run("UPDATE media SET path = ? WHERE path = ?", [new, old]) }
            set("folder", folder.path); set("folderId", folder.id)
        }
    }

    /// The chat's folder name: chosen once, so a renamed chat keeps it.
    func chatFolder(_ conv: String, name: String, hash: String) -> String {
        if let known = rows("SELECT folder FROM chats WHERE conv = ?", [conv]).first?.first { return known }
        let taken = Set(rows("SELECT folder FROM chats").compactMap(\.first))
        let folder = MediaName.chatFolder(name, hash: hash, taken: taken)
        run("INSERT INTO chats(conv, folder) VALUES(?,?)", [conv, folder])
        return folder
    }

    // MARK: SQLite

    private func meta(_ key: String) -> String? { rows("SELECT value FROM meta WHERE key = ? AND value IS NOT NULL", [key]).first?.first }
    private func set(_ key: String, _ value: String?) { run("INSERT OR REPLACE INTO meta(key, value) VALUES(?,?)", [key, value as Any]) }

    private func transaction(_ body: () -> Void) {
        sqlite3_exec(db, "SAVEPOINT t", nil, nil, nil)
        body()
        sqlite3_exec(db, "RELEASE t", nil, nil, nil)
    }

    @discardableResult
    private func run(_ sql: String, _ values: [Any]) -> Bool { step(sql, values) { _ in } }

    private func rows(_ sql: String, _ values: [Any] = []) -> [[String]] {
        var all: [[String]] = []
        _ = step(sql, values) { statement in
            all.append((0..<sqlite3_column_count(statement)).map { sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? "" })
        }
        return all
    }

    private func step(_ sql: String, _ values: [Any], _ row: (OpaquePointer) -> Void) -> Bool {
        lock.withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (i, value) in values.enumerated() {
                switch value {
                case let v as String: sqlite3_bind_text(statement, Int32(i + 1), v, -1, transient)
                case let v as Int: sqlite3_bind_int64(statement, Int32(i + 1), Int64(v))
                case let v as Int64: sqlite3_bind_int64(statement, Int32(i + 1), v)
                case let v as Double: sqlite3_bind_double(statement, Int32(i + 1), v)
                default: sqlite3_bind_null(statement, Int32(i + 1))
                }
            }
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: row(statement)
                case SQLITE_DONE: return true
                default: return false
                }
            }
        }
    }
}

/// Reads what Zalo's client has: which messages hold media (ids only) and which files it downloaded for them.
enum ZaloMedia {
    enum Problem: Error, Equatable { case unreadable }

    private static func kind(_ type: String) -> LocalMedia.Kind? {
        switch type {
        case "2", "11": .photo
        case "3": .voice
        case "18": .video
        case "19": .file
        default: nil
        }
    }

    /// The media messages since `since` of the chats whose database changed after `changedSince`. Throws when the layout is not
    /// the one known, so that "nothing new" is never claimed by mistake. A chat deleted meanwhile is simply not there.
    static func list(messages directory: URL, since: Date, changedSince: Date?, account: String) throws -> [MediaItem] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { throw Problem.unreadable }
        var items: [MediaItem] = []
        for name in names where name.hasSuffix(".db") {
            let url = directory.appendingPathComponent(name)
            if let changedSince {
                let changed = [url.path, url.path + "-wal"].compactMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }.max()
                guard let changed else { continue }
                if changed < changedSince { continue }
            }
            items += try messages(in: url, conv: String(name.dropLast(3)), since: since, account: account)
        }
        return items
    }

    private static func messages(in url: URL, conv: String, since: Date, account: String, id: String? = nil) throws -> [MediaItem] {
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close_v2(db) }
        // Read-only, and through the same SQLite library as `SQLiteHost`, which shares its locks within the process.
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if !FileManager.default.fileExists(atPath: url.path) { return [] }
            throw Problem.unreadable
        }
        sqlite3_busy_timeout(db, 1000)
        let sql = "SELECT msgId, cliMsgId, msgType, sendDttm, fromUid FROM message WHERE msgType IN (2, 3, 11, 18, 19) AND CAST(sendDttm AS INTEGER) >= ?"
            + (id == nil ? "" : " AND (msgId = ? OR cliMsgId = ?)")
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            if !FileManager.default.fileExists(atPath: url.path) || isEmpty(db) { return [] }
            throw Problem.unreadable
        }
        sqlite3_bind_int64(statement, 1, Int64(max(0, since.timeIntervalSince1970) * 1000))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let id { for n in 2...3 { sqlite3_bind_text(statement, Int32(n), id, -1, transient) } }
        var items: [MediaItem] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                let c = (0..<5).map { sqlite3_column_text(statement, Int32($0)).map { String(cString: $0) } ?? "" }
                guard let kind = kind(c[2]), let ms = Double(c[3]), !c[0].isEmpty else { continue }
                items.append(MediaItem(conv: conv, msgId: c[0], cliMsgId: c[1], kind: kind, date: Date(timeIntervalSince1970: ms / 1000), mine: c[4] == "0" || c[4] == account))
            case SQLITE_DONE: return items
            default: throw Problem.unreadable
            }
        }
    }

    /// A database that was just made has no tables yet.
    private static func isEmpty(_ db: OpaquePointer?) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sqlite_master", -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { return false }
        return sqlite3_column_int(statement, 0) == 0
    }

    /// All media messages of a chat, by the ids the app may know them by.
    static func all(messages directory: URL, conv: String, account: String) -> [String: MediaItem] {
        guard isChatId(conv) else { return [:] }
        var found: [String: MediaItem] = [:]
        for item in (try? messages(in: directory.appendingPathComponent(conv + ".db"), conv: conv, since: .distantPast, account: account)) ?? [] {
            for id in item.ids { found[id + "|" + item.kind.rawValue] = item }
        }
        return found
    }

    private static func isChatId(_ conv: String) -> Bool { !conv.isEmpty && conv.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    /// One message by an id the app knows it by.
    static func item(messages directory: URL, conv: String, id: String, kind: LocalMedia.Kind, account: String) -> MediaItem? {
        guard isChatId(conv) else { return nil }
        let all = (try? messages(in: directory.appendingPathComponent(conv + ".db"), conv: conv, since: .distantPast, account: account, id: id)) ?? []
        return all.first { $0.kind == kind }
    }

    /// The downloaded file that belongs to the item: a video's preview lies beside the video, under the same number.
    static func pick(_ item: MediaItem, from downloads: [String: [URL]]) -> URL? {
        let files = item.ids.lazy.compactMap { downloads[item.conv + "|" + $0] }.flatMap { $0 }
        return files.first { file in
            let kinds = Set(file.deletingLastPathComponent().pathComponents.suffix(2))
            switch item.kind {
            case .photo: return kinds.contains("picture")
            case .video: return kinds.contains("video") && VideoPoster.isVideo(file)
            case .voice: return kinds.contains("voice")
            case .file: return kinds.isDisjoint(with: ["picture", "video", "voice"])
            case .videoThumb: return false
            }
        }
    }

    /// Zalo's own downloads: `resource/<chat>/<picture|video|…>/<numbers>_…`, where one of the numbers is the client id.
    /// Keyed by chat and number. A file younger than `settled` may still be growing.
    static func downloads(_ resource: URL, now: Date = .now, settled: TimeInterval = 60) -> [String: [URL]] {
        var found: [String: [URL]] = [:]
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: resource, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [:] }
        let depth = resource.standardizedFileURL.pathComponents.count
        for case let file as URL in files {
            let parts = file.standardizedFileURL.pathComponents
            guard parts.count >= depth + 3, let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  (values.fileSize ?? 0) > 0, let changed = values.contentModificationDate, now.timeIntervalSince(changed) >= settled else { continue }
            for number in file.lastPathComponent.split(whereSeparator: { !$0.isNumber }) where number.count >= 10 {
                found[parts[depth] + "|" + number, default: []].append(file)
            }
        }
        return found
    }
}
