import Foundation
import JavaScriptCore
import Testing
import WebKit
@testable import Olaz

/// Found by an independent review: pages that end while something of theirs is still on its way.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct LifecycleReviewTests {
    private final class Page: Sendable { var id: ObjectIdentifier { ObjectIdentifier(self) } }
    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock(); private var stored: Result<T, Error>?
        var result: Result<T, Error>? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }
    private static let slow = "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 12000000) SELECT count(*) AS n FROM c"

    private func host() -> SQLiteHost { SQLiteHost(root: FileManager.default.temporaryDirectory.appendingPathComponent("olaz-lifecycle-\(UUID())")) }
    private func st(_ query: String) -> SQLiteHost.Statement { .init(query: query, params: []) }
    /// nil when it has not answered in time.
    private func outcome<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> T) async -> Result<T, Error>? {
        let box = Box<T>()
        Task { do { box.result = .success(try await body()) } catch { box.result = .failure(error) } }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, box.result == nil { try? await Task.sleep(for: .milliseconds(20)) }
        return box.result
    }

    /// The order of a logout: the worker, which waits, ends before the main page, which migrates.
    @Test func anEndedWaiterDoesNotTakeTheMigrationOver() async throws {
        let h = host(), a = Page(), b = Page(), c = Page()
        #expect(try await h.open("m", requestedVersion: 5, sessional: false, owner: a.id).migrate)
        let waiter = Task { try await h.open("m", requestedVersion: 5, sessional: false, owner: b.id) }
        try await Task.sleep(for: .milliseconds(150))
        h.pageEnded(b.id)
        h.pageEnded(a.id)
        await #expect(throws: (any Error).self) { try await waiter.value }
        #expect(try await outcome(4) { try await h.open("m", requestedVersion: 5, sessional: false, owner: c.id).migrate }?.get() == true)
    }

    /// The page reloads (same bridge, so the same owner) while its own open is queued behind a statement.
    @Test func anOpenFromBeforeTheReloadDoesNotClaim() async throws {
        let h = host(), a = Page()
        _ = try await h.run("m", st("CREATE TABLE t (v TEXT)"))
        let busy = Task { _ = try await h.all("m", .init(query: Self.slow, params: [])) }
        try await Task.sleep(for: .milliseconds(100))
        let stale = Task { try await h.open("m", requestedVersion: 5, sessional: false, owner: a.id) }
        try await Task.sleep(for: .milliseconds(100))
        h.pageEnded(a.id)
        await #expect(throws: (any Error).self) { try await stale.value }
        try await busy.value
        #expect(try await outcome(4) { try await h.open("m", requestedVersion: 5, sessional: false, owner: a.id).migrate }?.get() == true)
    }

    /// A version read before another page finished migrating must not start a second migration of the same schema.
    @Test func aStaleVersionDoesNotMigrateAgain() async throws {
        for _ in 0..<40 {
            let h = host()
            _ = try await h.run("m", st("CREATE TABLE t (v TEXT)"))
            let migrations = Box<Int>()
            migrations.result = .success(0)
            let lock = NSLock()
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<6 {
                    group.addTask {
                        let page = Page()
                        guard let r = try? await h.open("m", requestedVersion: 5, sessional: false, owner: page.id), r.migrate else { return }
                        _ = try? await h.run("m", .init(query: "PRAGMA user_version=5", params: []))
                        lock.withLock { migrations.result = .success(((try? migrations.result?.get()) ?? 0) + 1) }
                        h.migrated("m", owner: page.id)
                    }
                }
            }
            #expect(try migrations.result?.get() == 1)
            await h.closeAll()
        }
    }

    @Test func aDeleteDoesNotHoldUpOtherDatabases() async throws {
        let h = host()
        _ = try await h.run("m", st("CREATE TABLE t (v TEXT)"))
        let busy = Task { _ = try await h.all("m", .init(query: Self.slow, params: [])) }
        try await Task.sleep(for: .milliseconds(100))
        let deletion = Task { await h.delete("m") }
        try await Task.sleep(for: .milliseconds(100))
        let start = Date()
        _ = try await h.all("other", st("SELECT 1"))
        #expect(Date().timeIntervalSince(start) < 0.2)
        try await busy.value
        await deletion.value
    }

    // MARK: Pages

    @MainActor private func app() throws -> (ZaloMainProcess, HostHarness) {
        let process = ZaloMainProcess(platform: ZaloPlatform(appVersion: "0", userData: FileManager.default.temporaryDirectory.appendingPathComponent("olaz-lifecycle-\(UUID())")))
        let sqlite = try #require(process.sqlite)
        let harness = try HostHarness(files: ["index.html": "<script>window.seen={main:{}}</script>"]) { sqlite.install(on: $0) }
        process.host = harness.host
        return (process, harness)
    }

    private static let open = "return (await window.__zaloBridge.callAsync('$znode.sqliteHost.open', ['m', 5, false])).migrate"

    /// The engine's own wiring, not a copy of it: a navigation ends the page, a navigation that never commits does not.
    @MainActor @Test func theEngineEndsAPageWhenTheNextOneCommits() async throws {
        let (process, harness) = try app()
        defer { harness.host.shutdown() }
        let engine = ZaloEngine()
        engine.adopt(host: harness.host, mainProcess: process)
        _ = try await harness.load(expecting: ["main"])
        #expect(await harness.host.evaluate(Self.open) as? Bool == true)
        let waiting = Box<Bool>()
        let sqlite = try #require(process.sqlite)
        Task { waiting.result = .success(try await sqlite.open("m", requestedVersion: 5, sessional: false).migrate) }
        // A navigation that starts but is stopped leaves the page alive: it still owns its migration.
        harness.host.webView(harness.host.webView, didStartProvisionalNavigation: nil)
        harness.host.load(.login, query: [:])
        harness.host.webView.stopLoading()
        try await Task.sleep(for: .milliseconds(400))
        #expect(waiting.result == nil)
        #expect(await harness.host.evaluate("return !!window.seen") as? Bool == true)
        harness.host.load(.main, query: [:])
        for _ in 0..<100 where waiting.result == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try waiting.result?.get() == true)
    }

    @MainActor @Test func theWorkerPagesEndIsReported() async throws {
        let (process, harness) = try app()
        defer { harness.host.shutdown() }
        let sqlite = try #require(process.sqlite)
        process.observe(worker: harness.host)
        _ = try await harness.load(expecting: ["main"])
        #expect(await harness.host.evaluate(Self.open) as? Bool == true)
        let waiting = Box<Bool>()
        Task { waiting.result = .success(try await sqlite.open("m", requestedVersion: 5, sessional: false).migrate) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(waiting.result == nil)
        harness.host.load(.main, query: [:])
        for _ in 0..<100 where waiting.result == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try waiting.result?.get() == true)
    }

    /// The page of the account that signed out lives on until the login page commits.
    @MainActor @Test func stateFromTheOldPageIsIgnoredAfterSignOut() {
        let engine = ZaloEngine()
        engine.handle(ZaloMainProcess.Event.loggedOut)
        engine.handle(state: ["page": "main", "user": ["userId": "u1", "displayName": "First Account", "phoneNumber": "0900000000"]])
        engine.handle(state: ["page": "main", "conversations": [["id": "c1", "name": "A friend"]], "reset": true])
        engine.handle(state: ["page": "main", "transfer": ["phase": "transferring"]])
        #expect(engine.profile == nil && engine.conversations.isEmpty && engine.transfer == nil)
        engine.handle(ZaloMainProcess.Event.loginSucceeded)
        engine.handle(state: ["page": "main", "transfer": ["phase": "transferring"]])
        #expect(engine.transfer != nil)
        engine.forgetAccount()
    }

    /// The whole account goes, also when the server ends the session.
    @MainActor @Test func beingSignedOutForgetsTheAccount() {
        let engine = ZaloEngine()
        engine.handle(ZaloMainProcess.Event.loginSucceeded)
        engine.handle(state: ["page": "main", "transfer": ["phase": "transferring"]])
        engine.failedDrafts.stash(ComposerDraft(text: "unsent"), for: "c1")
        engine.handle(ZaloMainProcess.Event.loggedOut)
        #expect(engine.transfer == nil && !engine.failedDrafts.has("c1") && !TransferGuard.isHoldingAwake)
    }

    // MARK: Log

    @MainActor @Test func routerTraceHoldsNoErrorText() async throws {
        let main = ZaloBridge(), worker = ZaloBridge(), router = SharedWorkerRouter()
        router.install(on: main); router.install(on: worker); router.registerWorker(worker)
        var lines: [String] = []
        router.trace = { lines.append($0) }
        _ = try await worker.handler("shared-worker-handle")?(["SYNC"])
        _ = try await main.handler("shared-worker-run")?([["id": "1", "type": "SYNC"]])
        let key = try #require(lines.compactMap { $0.split(separator: " ").first { $0.hasPrefix("id=") }.map { String($0.dropFirst(3)) } }.first)
        _ = try await worker.handler("shared-worker-resp")?([["id": key, "error": ["message": "cannot store 'see you, Lan' for 0901234567"]]])
        #expect(lines.contains { $0.contains("error") })
        #expect(!lines.joined().contains("0901234567") && !lines.joined().contains("Lan"))
    }

    /// Diagnostic lines are written to disk as they are, so no adapter puts an official error's text into one.
    @MainActor @Test func adaptersDoNotLogErrorTexts() throws {
        let directory = try #require(ResourceLocator.url(forSubdirectory: "HostScripts"))
        let secrets = ["'see you at 5, Lan'", "new Error('see you at 5, Lan')", "{ message: 'see you at 5, Lan', err_msg: 'Lan' }", "{ code: 'see you, Lan' }", "'0901234567'", "{ error_code: '0901234567' }"]
        var functions = 0
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "js" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let place = "\(file.lastPathComponent):\(number + 1)"
                // What turns an error into text for the log, tried on errors that carry a message.
                if let match = line.firstMatch(of: #/^  const (scrubErr|scrub|errName|errorName) = \(e\) => .*;$/#) {
                    functions += 1
                    let context = try #require(JSContext())
                    context.evaluateScript(String(line).replacingOccurrences(of: "const \(match.1)", with: "var f"))
                    for secret in secrets {
                        let text = context.evaluateScript("f(\(secret))")?.toString() ?? ""
                        #expect(!text.contains("Lan") && !text.contains("0901234567") && !text.isEmpty, "\(place) \(secret) -> \(text)")
                    }
                    #expect(context.evaluateScript("f({ code: 'ENOENT' })")?.toString() == (match.1 == "errorName" ? "error" : "ENOENT"), "\(place)")
                }
                // Nothing else may put an error into a line.
                guard let call = line.range(of: #"\bdiag\("#, options: .regularExpression) else { continue }
                let logged = line[call.lowerBound...].prefix { $0 != ";" }
                for bad in [".message", "errText(", "+ e)", "String(e", "err_msg"] { #expect(!logged.contains(bad), "\(place) \(bad)") }
            }
        }
        #expect(functions >= 10)
    }

    @Test func migrationsAreNotEndedByATimer() throws {
        let url = try #require(ResourceLocator.url(for: "sqlite-host.js", in: "HostScripts"))
        let source = try String(contentsOf: url, encoding: .utf8)
        // A timeout may give up waiting, but only the renderer's answer (or the page's end) releases the migration.
        #expect(!source.contains("await withTimeout(invokeRenderer"))
    }
}
