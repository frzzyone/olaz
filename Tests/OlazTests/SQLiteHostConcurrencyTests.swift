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

    /// Whether `task` finishes within `seconds` (a hung task is left behind).
    private func finishes<T: Sendable>(_ task: Task<T, Error>, within seconds: Double) async -> Bool {
        let done = Counter()
        Task { _ = try? await task.value; done.add() }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, done.count == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        return done.count > 0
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
}
