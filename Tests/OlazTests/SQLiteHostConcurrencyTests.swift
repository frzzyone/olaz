import Testing
import Foundation
import SQLite3
@testable import Olaz

/// Pages (the main window, the hidden shared-worker window) open, migrate and close the same databases at once.
@Suite struct SQLiteHostConcurrencyTests {
    private func host() throws -> SQLiteHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OlazSQLiteConcurrency-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return SQLiteHost(root: root)
    }

    private static func statement(_ query: String, _ params: [Any] = []) -> SQLiteHost.Statement {
        SQLiteHost.Statement(query: query, params: params)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0, highest = 0
        func enter() { lock.withLock { value += 1; highest = max(highest, value) } }
        func leave() { lock.withLock { value -= 1 } }
        func add(_ n: Int = 1) { lock.withLock { value += n } }
        var count: Int { lock.withLock { value } }
        var peak: Int { lock.withLock { highest } }
    }

    /// A page: its identity is what the host ties a migration to.
    private final class Page: Sendable {
        var id: ObjectIdentifier { ObjectIdentifier(self) }
    }

    private final class Outcome<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<T, Error>?
        func set(_ result: Result<T, Error>) { lock.withLock { stored = result } }
        var result: Result<T, Error>? { lock.withLock { stored } }
    }

    /// The task's value, or nil when it has not finished within `seconds` (a hung task is left behind, not awaited).
    private func value<T: Sendable>(of task: Task<T, Error>, within seconds: Double) async throws -> T? {
        let outcome = Outcome<T>()
        Task { outcome.set(await task.result) }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, outcome.result == nil { try? await Task.sleep(for: .milliseconds(20)) }
        return try outcome.result?.get()
    }

    @Test func racingOpensOfANewDatabaseAllSucceed() async throws {
        let failures = Counter()
        for _ in 0..<100 {
            let h = try host()
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        do { _ = try await h.all("user/messages", Self.statement("SELECT 1")) } catch { failures.add() }
                    }
                }
            }
            await h.closeAll()
        }
        #expect(failures.count == 0)
    }

    @Test func reopeningWhileTheLastConnectionClosesIsNotBusy() async throws {
        let h = try host()
        _ = try await h.run("user/messages", Self.statement("CREATE TABLE t (v TEXT)"))
        let busy = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<500 {
                        do { _ = try await h.all("user/messages", Self.statement("SELECT COUNT(*) FROM t")) }
                        catch let error as SQLiteHost.SQLiteError { if error.errno == SQLITE_BUSY { busy.add() } }
                        catch {}
                    }
                }
            }
            group.addTask { for _ in 0..<500 { await h.close("user/messages") } }
        }
        #expect(busy.count == 0)
    }

    @Test func onePageMigratesWhileTheOtherWaits() async throws {
        var doubles = 0, failures = 0
        for _ in 0..<100 {
            let h = try host()
            let migrating = Counter()
            let page: @Sendable () async -> Bool = {
                let me = Page()
                do {
                    let opened = try await h.open("user/messages", requestedVersion: 5, sessional: false, owner: me.id)
                    guard opened.migrate else { return true }
                    migrating.enter()
                    try? await Task.sleep(for: .milliseconds(3))
                    _ = try await h.run("user/messages", Self.statement("PRAGMA user_version = 5"))
                    migrating.leave()
                    h.migrated("user/messages", owner: me.id)
                    return true
                } catch { return false }
            }
            async let first = page(), second = page()
            let results = await [first, second]
            failures += results.filter { !$0 }.count
            if migrating.peak > 1 { doubles += 1 }
            await h.closeAll()
        }
        #expect(doubles == 0)
        #expect(failures == 0)
    }

    @Test func aSlowMigrationIsNotTakenOverWhileItsPageLives() async throws {
        let h = try host()
        let slow = Page(), other = Page()
        #expect(try await h.open("user/messages", requestedVersion: 5, sessional: false, owner: slow.id).migrate)
        let waiting = Task { try await h.open("user/messages", requestedVersion: 5, sessional: false, owner: other.id) }
        // Closing the database (another page's CLOSE_DB, a pool clean-up) is not the end of the migrating page either.
        await h.close("user/messages")
        await h.closeAll()
        #expect(try await value(of: waiting, within: 2) == nil)
        _ = try await h.run("user/messages", Self.statement("PRAGMA user_version = 5"))
        // Another page's late `migrated` does not end it; the owner's does.
        h.migrated("user/messages", owner: other.id)
        #expect(try await value(of: waiting, within: 0.5) == nil)
        h.migrated("user/messages", owner: slow.id)
        let opened = try await value(of: waiting, within: 3)
        #expect(opened?.userVersion == 5 && opened?.migrate == false)
    }

    @Test func aMigrationEndsWithItsPage() async throws {
        let h = try host()
        let dead = Page(), next = Page()
        #expect(try await h.open("user/messages", requestedVersion: 5, sessional: false, owner: dead.id).migrate)
        #expect(try await h.open("user/contacts", requestedVersion: 5, sessional: false, owner: dead.id).migrate)
        let waiting = Task { try await h.open("user/messages", requestedVersion: 5, sessional: false, owner: next.id) }
        try await Task.sleep(for: .milliseconds(100))
        h.pageEnded(dead.id) // reload, crash, navigation, logout: `migrated` never comes
        // The waiter takes the migration over, and a database nobody was waiting for is free again.
        let taken = try await value(of: waiting, within: 3)
        #expect(taken?.userVersion == 0 && taken?.migrate == true)
        let later = Task { try await h.open("user/contacts", requestedVersion: 5, sessional: false, owner: next.id) }
        #expect(try await value(of: later, within: 3)?.migrate == true)
    }

    @Test func statementsRacingCloseAllRunOnAnOpenConnection() async throws {
        let h = try host()
        _ = try await h.run("user/messages", Self.statement("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)"))
        let failures = Counter(), finished = Counter()
        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<8 {
                group.addTask {
                    for row in 0..<4000 {
                        do { _ = try await h.run("user/messages", Self.statement("INSERT INTO t (v) VALUES (?)", ["\(writer)-\(row)"])) }
                        catch { failures.add() }
                    }
                    finished.add()
                }
            }
            // Logout's `closeAll`, another page's CLOSE_DB: for as long as the writers run.
            group.addTask { while finished.count < 8 { await h.close("user/messages") } }
        }
        #expect(failures.count == 0)
        let count = try await h.get("user/messages", Self.statement("SELECT COUNT(*) AS n FROM t"))
        #expect(count?["n"] as? Int64 == 32000)
    }

    @Test func aWaitingOpenerSurvivesTheCloseOfItsConnection() async throws {
        let h = try host()
        let migrator = Page()
        #expect(try await h.open("user/messages", requestedVersion: 5, sessional: false, owner: migrator.id).migrate)
        let waiting = Task { try await h.open("user/messages", requestedVersion: 5, sessional: false) }
        try await Task.sleep(for: .milliseconds(100))
        await h.close("user/messages")
        _ = try await h.run("user/messages", Self.statement("PRAGMA user_version = 5"))
        h.migrated("user/messages", owner: migrator.id)
        let opened = try await value(of: waiting, within: 3)
        #expect(opened?.userVersion == 5 && opened?.migrate == false)
    }

    @Test func aStatementRacingDeleteDoesNotWriteToAnUnlinkedFile() async throws {
        let h = try host()
        let create = Self.statement("CREATE TABLE IF NOT EXISTS t (v TEXT)")
        for _ in 0..<150 {
            _ = try await h.run("user/messages", create)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<4 { group.addTask { for _ in 0..<20 { _ = try? await h.run("user/messages", create) } } }
                group.addTask { await h.delete("user/messages") }
            }
            // Whichever came last, the connection now open is the file on disk: what it stores survives a reopen.
            _ = try await h.run("user/messages", create)
            _ = try await h.run("user/messages", Self.statement("INSERT INTO t (v) VALUES ('kept')"))
            await h.close("user/messages")
            let kept = try? await h.get("user/messages", Self.statement("SELECT COUNT(*) AS n FROM t"))
            #expect(kept?["n"] as? Int64 == 1)
            await h.delete("user/messages")
        }
    }

    @Test func textWithAnEmbeddedNULIsStoredWhole() async throws {
        let h = try host()
        let text = "ab\u{0}cd"
        _ = try await h.run("user/messages", Self.statement("CREATE TABLE t (v TEXT)"))
        _ = try await h.run("user/messages", Self.statement("INSERT INTO t (v) VALUES (?)", [text]))
        try await h.runs("user/messages", query: "INSERT INTO t (v) VALUES (?)", rows: .init(value: [[text]]))
        let rows = try await h.all("user/messages", Self.statement("SELECT v FROM t WHERE v = ?", [text]))
        #expect(rows.map { $0["v"] as? String } == [text, text])
    }
}
