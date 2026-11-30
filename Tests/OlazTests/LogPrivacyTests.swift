import Foundation
import Testing
import JavaScriptCore
import WebKit
@testable import Olaz

/// The log on disk: nothing private in it, bounded, written off the main thread, and unable to stop the app.
@MainActor
@Suite(.serialized)
struct LogPrivacyTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OlazLog-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func theLogRotatesAtItsLimit() throws {
        let dir = directory()
        let log = EngineLog(directory: dir, maxBytes: 2000)
        for i in 0..<100 { log.write("line \(i) " + String(repeating: "x", count: 80)) }
        log.flush()
        let current = try String(contentsOf: log.url, encoding: .utf8)
        let previous = try String(contentsOf: dir.appendingPathComponent("engine.previous.log"), encoding: .utf8)
        #expect(current.utf8.count <= 2000 && previous.utf8.count <= 2000)
        #expect(current.hasSuffix(String(repeating: "x", count: 80) + "\n") && current.contains("line 99 "))
        #expect(!current.contains("line 0 ") && !previous.contains("line 0 "), "older lines are dropped")
        // The next run keeps this one as the previous log.
        let next = EngineLog(directory: dir, maxBytes: 2000)
        next.flush()
        #expect(try String(contentsOf: dir.appendingPathComponent("engine.previous.log"), encoding: .utf8) == current)
        #expect(try String(contentsOf: next.url, encoding: .utf8).isEmpty)
    }

    @Test func aFailedWriteIsIgnored() throws {
        let log = EngineLog(directory: directory(), maxBytes: 300)
        log.write("before")
        log.flush()
        // What a full disk or a file closed under the app looks like to the writer: the write fails.
        try log.writer.handle?.close()
        log.write("lost")
        log.flush()
        #expect(try String(contentsOf: log.url, encoding: .utf8).hasSuffix("before\n"))
        // No file at all (the folder cannot be created): nothing is written, nothing happens.
        let nowhere = EngineLog(directory: URL(fileURLWithPath: "/dev/null/olaz-logs"))
        nowhere.write("dropped")
        nowhere.flush()
    }

    @Test func writingDoesNotWaitForTheDisk() {
        let log = EngineLog(directory: directory())
        log.writer.queue.suspend()
        log.write("queued while the disk is busy")   // returns although the file queue is not running
        #expect((try? String(contentsOf: log.url, encoding: .utf8)) == "")
        log.writer.queue.resume()
        log.flush()
        #expect((try? String(contentsOf: log.url, encoding: .utf8))?.contains("queued while the disk is busy") == true)
    }

    @Test func bulkCallsAreNotLogged() {
        // A phone sync makes about 100,000 of the first two: the log would rotate before anyone could read it.
        for key in ["$znode.crypto.hash", "$znode.fs.access", "$zelectron.store.get", "$znode.sqliteHost.post", "$zlog.ZLog.info"] {
            #expect(!EngineLog.logsCall(key), "\(key)")
        }
        for key in ["$znode.crypto.hashFile", "$znode.fs.accessSync", "$znode.fsExtra.ensureDir", "ipc:shared-worker-run"] {
            #expect(EngineLog.logsCall(key), "\(key)")
        }
    }

    @Test func argumentShapesHoldNoKeysOrValues() {
        let shape = EngineLog.shape(["0901234567", ["3912345678": "Nguyễn Văn A", "token": "abc"], Data([1, 2, 3]), 5, true, ["x"]])
        #expect(shape == "(string, object{2}, bytes[3], number, bool, array[1])")
    }

    @Test func onlyLevelAndPositionOfOfficialOutputAreKept() {
        #expect(ConsoleHandler.diagnostic(["level": "error", "at": "main.4f2a.js:1:52341", "text": "token=abc"]) == "[error] @ main.4f2a.js:1:52341")
        #expect(ConsoleHandler.diagnostic(["level": "unhandled", "at": "", "text": "Nguyễn Văn A"]) == "[unhandled] @ ?")
        #expect(ConsoleHandler.diagnostic(["level": "warn", "at": "hello Nguyễn 0901234567", "text": ""]) == "[warn] @ ?", "a position is a script position or nothing")
        #expect(ConsoleHandler.diagnostic(["level": "log", "at": "", "text": "[chat] hi"]) == nil)
        #expect(ConsoleHandler.diagnostic(["level": "info", "at": "", "text": "x"]) == nil)
        #expect(ConsoleHandler.diagnostic("[chat] history page 2 of c1") == "[chat] history page 2 of c1")
        #expect(ConsoleHandler.diagnostic("[worker:error] dal-worker Cannot read name of Nguyễn @zalo-app://local/static/dal-worker.js:12") == "[worker:error] dal-worker @ dal-worker.js:12")
    }

    /// A real page: official code logging private data in every way the console offers, next to Olaz's own diagnostics.
    @Test func privateConsoleOutputNeverReachesTheLog() async throws {
        let secrets = ["Nguyễn Văn A", "0901234567", "zpw_sek=abc123", "em ơi tối nay"]
        let page = """
        <html><body><script>
        const user = { name: 'Nguyễn Văn A', phone: '0901234567', cookie: 'zpw_sek=abc123' };
        console.error('send failed for', user, new Error('em ơi tối nay'));
        console.warn('[adapter] em ơi tối nay');
        console.log('[chat] em ơi tối nay', user);
        console.info('[transfer] Nguyễn Văn A');
        Promise.reject(new Error('Nguyễn Văn A 0901234567'));
        Promise.reject({ message: 'em ơi tối nay', token: 'zpw_sek=abc123' });
        setTimeout(() => { throw new Error('zpw_sek=abc123 em ơi tối nay'); }, 0);
        try { Promise.resolve($zelectron.noSuchMember('0901234567', { text: 'em ơi tối nay' })).catch(() => {}); } catch {}
        webkit.messageHandlers.zlog.postMessage('[chat] own diagnostic');
        setTimeout(() => { window.seen = { main: {} }; }, 300);
        </script></body></html>
        """
        let harness = try HostHarness(files: ["index.html": page])
        var disk: [String] = []
        harness.host.onDiagnostic = { disk.append($0) }
        _ = try await harness.load(expecting: ["main"])
        try await Task.sleep(for: .milliseconds(200))

        for secret in secrets {
            #expect(!disk.contains { $0.contains(secret) }, "\(secret) in \(disk)")
            #expect(harness.log.consoleLines.contains { $0.contains(secret) }, "the in-memory console still shows \(secret)")
        }
        #expect(disk.contains("[chat] own diagnostic"))
        #expect(disk.contains { $0.wholeMatch(of: #/\[error\] @ index\.html:\d+:\d+/#) != nil }, "\(disk)")
        #expect(disk.contains { $0.wholeMatch(of: #/\[warn\] @ index\.html:\d+:\d+/#) != nil }, "\(disk)")
        #expect(disk.contains { $0.hasPrefix("[uncaught] @ index.html:") }, "\(disk)")
        #expect(disk.filter { $0.hasPrefix("[unhandled] @ ") }.count == 2, "\(disk)")
        #expect(disk.contains("[bridge:missing] $zelectron.noSuchMember (string, object)"), "\(disk)")
        #expect(!disk.contains { $0.contains("[adapter]") || $0.contains("[transfer]") }, "text that imitates a tag: \(disk)")
        harness.host.shutdown()
    }

    /// The scripts whose log lines changed still parse (a syntax error would silently disable a whole script).
    @Test func theChangedScriptsParse() throws {
        let context = try #require(JSContext())
        let scripts = ["console": ConsoleHandler.script, "worker prelude": AsarSchemeHandler.workerPrelude]
            .merging(["bridge", "state-adapter", "local-modules", "sqlite-host"].map { ($0, OfficialClientHost.hostScript($0)) }) { a, _ in a }
        for (name, source) in scripts {
            #expect(!source.isEmpty, "\(name)")
            context.exception = nil
            context.setObject(source, forKeyedSubscript: "source" as NSString)
            context.evaluateScript("new Function(source)")
            #expect(context.exception == nil, "\(name): \(context.exception?.toString() ?? "")")
        }
    }
}
