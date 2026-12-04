import Foundation
import os
import SQLite3

/// Media of this account's messages that is already in a folder on this Mac (rescued from the phone, archived), so that it
/// shows in its chat after Zalo's servers have dropped it. Only looked up and read: never downloaded, written or deleted,
/// and not reachable from web content.
///
/// The index is `Application Support/Olaz/local-media/<user id>.sqlite`:
///   meta(key, value)             version = 1, account = <user id>, root = absolute path of the folder
///   media(conv, id, kind, path)  kind = photo | video | videoThumb | voice | file; `path` is relative to the root.
/// A message has a row per id it can have in the app (own messages: client id, others: server id).
@MainActor
@Observable
final class LocalMedia {
    enum Kind: String { case photo, video, videoThumb, voice, file }

    struct Index: Sendable {
        var root: String
        var paths: [String: String]
    }

    private(set) var account: String?
    private var index: Index?
    /// What Olaz keeps itself (`MediaKeeper`), beside what was rescued.
    private var kept: Index?
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Whether a path stays inside its folder, resolved once rather than in every view pass; a read checks again
    /// (`MediaLoader.isAllowedLocalFile`).
    @ObservationIgnored private var inside: [String: Bool] = [:]

    init(directory: URL = ZaloPlatform.defaultUserData.deletingLastPathComponent().appendingPathComponent("local-media", isDirectory: true)) {
        self.directory = directory
    }

    /// Reads the account's index. Nothing is shown until it is read, and nothing of another account ever.
    @discardableResult
    func use(account id: String) -> Task<Void, Never>? {
        guard id != account else { return loading }
        clear()
        account = id
        guard Self.isAccountId(id) else { return nil }
        let url = directory.appendingPathComponent(id + ".sqlite")
        loading = Task { [weak self] in
            let read = await Task.detached(priority: .utility) { Self.read(url, account: id) }.value
            guard let self, self.account == id, let read else { return }
            self.index = read
            self.setRoots()
        }
        return loading
    }

    func clear() {
        loading?.cancel()
        loading = nil
        account = nil
        index = nil
        kept = nil
        setRoots()
    }

    nonisolated static func isAccountId(_ id: String) -> Bool { !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    /// The media folder's content; its path is resolved here, so that links inside cannot lead out of it.
    func useKept(_ index: Index?) {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        kept = index.map { realpath($0.root, &buffer) != nil ? Index(root: String(cString: buffer), paths: $0.paths) : $0 }
        setRoots()
    }

    /// Together: each change is drawn.
    func addKept(_ new: [(conv: String, id: String, kind: Kind, path: String)]) {
        guard var changed = kept else { return }
        kept = nil      // one owner, so that the paths are not copied
        for entry in new { changed.paths[Self.key(entry.conv, entry.id, entry.kind.rawValue)] = entry.path }
        kept = changed
        inside = [:]
    }

    var rescuedPathCount: Int { Set(index?.paths.values.map { $0 } ?? []).count }

    /// The rescued files: one entry for each message and kind, with the ids the message has.
    struct Rescued: Sendable { var conv: String; var ids: [String]; var kind: Kind; var url: URL }
    var rescuedRoot: URL? { index.map { URL(fileURLWithPath: $0.root, isDirectory: true) } }

    func rescuedFiles(without keptPaths: [String: String]) -> [Rescued] {
        guard let index else { return [] }
        var found: [String: Rescued] = [:]
        for (key, path) in index.paths where keptPaths[key] == nil {
            let parts = key.components(separatedBy: "|")
            guard parts.count == 3, let kind = Kind(rawValue: parts[2]) else { continue }
            found["\(parts[0])|\(parts[2])|\(path)", default: Rescued(conv: parts[0], ids: [], kind: kind, url: URL(fileURLWithPath: index.root).appendingPathComponent(path))].ids.append(parts[1])
        }
        return Array(found.values)
    }

    // MARK: Files a cloud app does not provide

    private nonisolated static let unavailable = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])
    /// For a minute the file counts as absent, so that the official client is asked instead.
    nonisolated static func noteUnavailable(_ url: URL) { unavailable.withLock { $0[url.path] = Date.now.addingTimeInterval(60) } }
    nonisolated static func isUnavailable(_ url: URL, now: Date = .now) -> Bool { unavailable.withLock { ($0[url.path] ?? .distantPast) > now } }
    nonisolated static func forgetUnavailable() { unavailable.withLock { $0 = [:] } }

    private func setRoots() { inside = [:]; MediaLoader.localMediaRoots = [kept?.root, index?.root].compactMap { $0 } }

    /// The file of a message, if there is one and it still is a regular file inside its folder.
    func file(_ conversationId: String, _ messageId: String, _ kind: Kind) -> URL? {
        file(in: kept, conversationId, messageId, kind) ?? rescued(conversationId, messageId, kind)
    }

    func rescued(_ conversationId: String, _ messageId: String, _ kind: Kind) -> URL? { file(in: index, conversationId, messageId, kind) }

    private func file(in index: Index?, _ conversationId: String, _ messageId: String, _ kind: Kind) -> URL? {
        guard let index, let path = index.paths[Self.key(conversationId, messageId, kind.rawValue)] else { return nil }
        let url = URL(fileURLWithPath: index.root).appendingPathComponent(path)
        guard !Self.isUnavailable(url) else { return nil }
        let isInside = inside[url.path] ?? Self.isInside(url, root: index.root)
        inside[url.path] = isInside
        guard isInside, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return url
    }

    nonisolated static func key(_ conversation: String, _ id: String, _ kind: String) -> String { conversation + "|" + id + "|" + kind }

    /// `root` has its links resolved (see `read`); a path that leaves it through `..` or a link is not inside.
    nonisolated static func isInside(_ url: URL, root: String) -> Bool {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(url.path, &buffer) != nil else { return false }
        return String(cString: buffer).hasPrefix(root + "/")
    }

    /// Nil for a missing, damaged or foreign index.
    nonisolated static func read(_ url: URL, account: String) -> Index? {
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        func rows(_ sql: String, _ columns: Int32, _ body: ([String]) -> Void) -> Bool {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: body((0..<columns).map { sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? "" })
                case SQLITE_DONE: return true
                default: return false
                }
            }
        }
        var meta: [String: String] = [:], paths: [String: String] = [:]
        guard rows("SELECT key, value FROM meta", 2, { meta[$0[0]] = $0[1] }),
              meta["version"] == "1", meta["account"] == account, let folder = meta["root"], folder.hasPrefix("/"),
              rows("SELECT conv, id, kind, path FROM media", 4, { paths[key($0[0], $0[1], $0[2])] = $0[3] }) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(folder, &buffer) != nil else { return nil }
        let root = String(cString: buffer)
        return root == "/" ? nil : Index(root: root, paths: paths)
    }
}
