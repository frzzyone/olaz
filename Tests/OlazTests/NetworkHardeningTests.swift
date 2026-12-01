import AppKit
import Network
import Testing
@testable import Olaz

/// A stand-in fingerprint helper: a Perl script that speaks the socket protocol and logs every command it reads.
/// `reply` runs per command with `$cmd $id $rest` and `out(...)`; WSSEND payloads are read into `$data`.
@MainActor
struct FakeHelper {
    let directory: URL
    let proxy: FingerprintProxy

    init(_ reply: String = "", raw: String? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fp" + UUID().uuidString.prefix(6))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = raw ?? """
            #!/usr/bin/perl
            use strict; use IO::Socket::UNIX; use Socket; use Time::HiRes 'sleep';
            open(my $log, '>>', '\(directory.path)/log'); $log->autoflush(1);
            print $log "START $$\\n";
            my $server = IO::Socket::UNIX->new(Type => SOCK_STREAM, Local => $ARGV[1], Listen => 1) or die;
            our $c = $server->accept; $c->autoflush(1);
            sub out { print $c @_ }
            while (defined(my $line = <$c>)) {
              chomp $line; our ($cmd, $id, $rest) = split / /, $line, 3; our $data = '';
              if ($cmd eq 'HELLO') { out("OK 1 fake\\n"); next }
              if ($cmd eq 'WSSEND') { my (undef, $n) = split / /, $rest; read($c, $data, $n) }
              print $log "$cmd $id " . ($cmd eq 'WSSEND' ? substr($data, 0, 8) : substr($rest // '', 0, 300)) . "\\n";
              \(reply)
            }
            """
        let helper = directory.appendingPathComponent("h")
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        proxy = FingerprintProxy(helper: helper, socketDirectory: directory)
    }

    var log: [String] {
        let text = (try? String(contentsOf: directory.appendingPathComponent("log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func logged(_ prefix: String) -> [String] { log.filter { $0.hasPrefix(prefix) } }

    func stop() {
        proxy.shutdown()
        for line in logged("START ") { if let pid = pid_t(line.dropFirst(6)) { kill(pid, SIGKILL) } }
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
func eventually(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// Counts the requests that reach a local HTTP server.
final class CountingServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var seen: [String] = []
    var requests: [String] { lock.withLock { seen } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                self.lock.withLock { self.seen.append(String(decoding: data ?? Data(), as: UTF8.self)) }
                connection.send(content: Data("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nhi".utf8),
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        while port == 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    deinit { listener.cancel() }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct NetworkHardeningTests {
    static let head = #"out("RESHEAD $id {\"status\":200,\"headers\":[[\"Content-Length\",\"1000\"]]}\nCHUNK $id 3\nabc");"#

    // MARK: 3.1 Transfers

    private func loader(_ helper: FakeHelper) -> MediaLoader {
        MediaLoader(cacheDirectory: helper.directory.appendingPathComponent("cache"), fingerprint: helper.proxy)
    }

    private func published(_ loader: MediaLoader) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: loader.filesDirectory.path)) ?? []).sorted()
    }

    @Test func cancelledDownloadIsNotKept() async throws {
        let helper = try FakeHelper("if ($cmd eq 'REQ') { \(Self.head) }")
        defer { helper.stop() }
        let loader = loader(helper)
        let url = URL(string: "https://127.0.0.1:1/file.bin")!
        for attempt in 1...2 {
            let task = Task { try await loader.localFile(for: url) }
            #expect(await eventually { helper.logged("REQ").count == attempt })
            try await Task.sleep(for: .milliseconds(300))
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            // The flight may still be cleaning up after the caller was let go.
            #expect(await eventually { published(loader).isEmpty }, "\(published(loader))")
            #expect(await eventually { helper.logged("CANCEL").count == attempt }, "the transfer went on upstream")
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(published(loader).isEmpty)
    }

    @Test func streamWithoutEndIsNotKept() async throws {
        let helper = try FakeHelper()
        defer { helper.stop() }
        let (events, body) = AsyncThrowingStream<FingerprintProxy.StreamEvent, Error>.makeStream()
        body.yield(.chunk(Data("abc".utf8)))
        body.finish()
        let head = FingerprintProxy.ResponseHead(status: 200, statusText: "", headers: [], url: "")
        await #expect(throws: (any Error).self) {
            try await loader(helper).streamToPartFile(events, directory: helper.directory, progress: nil, head: head)
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: helper.directory.path).filter { $0.hasSuffix(".part") }
        #expect(left.isEmpty)
    }

    @Test func refusedStreamIsCancelledUpstream() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { out("RESHEAD $id {\"status\":404}\nCHUNK $id 3\nabc") }"#)
        defer { helper.stop() }
        await #expect(throws: (any Error).self) { try await loader(helper).localFile(for: URL(string: "https://127.0.0.1:1/f")!) }
        #expect(await eventually { helper.logged("CANCEL").count == 1 })
    }

    @Test func cancelledRequestsAreNeverSent() async throws {
        let helper = try FakeHelper()
        defer { helper.stop() }
        #expect(await helper.proxy.ready(seconds: 5))
        let request = FingerprintProxy.Request(url: URL(string: "http://127.0.0.1:1/")!)
        for streaming in [false, true] {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                if streaming { _ = try await helper.proxy.stream(request) } else { _ = try await helper.proxy.perform(request) }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(helper.logged("REQ").isEmpty)
    }

    // MARK: 3.2 Frames

    @Test func largeResponseIsParsedInLinearTime() async throws {
        let helper = try FakeHelper("""
            if ($cmd eq 'REQ') {
              out('RES ' . $id . ' {"status":200,"bodyB64":"', 'QUFB' x 11184810, '"}', "\\n");
              out("WSMSG w1 text 2\\nhi");
            }
            """)
        defer { helper.stop() }
        #expect(await helper.proxy.ready(seconds: 5))
        var frames = 0
        helper.proxy.setWebSocketHandler(id: 1) { _ in frames += 1 }
        let start = ContinuousClock.now
        let response = try await helper.proxy.perform(.init(url: URL(string: "http://127.0.0.1:1/")!))
        #expect(response.body.count == 33_554_430)
        #expect(ContinuousClock.now - start < .seconds(20)) // a quadratic scan takes minutes
        #expect(await eventually { frames == 1 })
    }

    // MARK: 3.3 Writing

    @Test func mainThreadDoesNotWaitForAStoppedHelper() async throws {
        let helper = try FakeHelper("if ($cmd eq 'WSOPEN') { out(\"WSOPENED $id {}\\n\"); sleep(60) }")
        defer { helper.stop() }
        _ = try await helper.proxy.webSocketOpen(id: 1, url: URL(string: "ws://127.0.0.1:1/")!, headers: [], protocols: [])
        var errors = 0
        helper.proxy.setWebSocketHandler(id: 1) { if case .error = $0 { errors += 1 } }
        // Unstick a main thread that does wait, so that this test fails instead of hanging.
        let pid = try #require(helper.logged("START").first.flatMap { pid_t($0.dropFirst(6)) })
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { kill(pid, SIGKILL) }
        let start = ContinuousClock.now
        for _ in 0..<20 { helper.proxy.webSocketSend(id: 1, data: Data(count: 1 << 20)) }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(errors == 0)
        // Bounded: far more than the limit ends the socket instead of filling memory.
        for _ in 0..<20 { helper.proxy.webSocketSend(id: 1, data: Data(count: 8 << 20)) }
        #expect(await eventually(2) { errors == 1 })
    }

    @Test func framesKeepTheirOrder() async throws {
        let helper = try FakeHelper("if ($cmd eq 'WSOPEN') { out(\"WSOPENED $id {}\\n\") }")
        defer { helper.stop() }
        _ = try await helper.proxy.webSocketOpen(id: 1, url: URL(string: "ws://127.0.0.1:1/")!, headers: [], protocols: [])
        for i in 0..<500 { helper.proxy.webSocketSend(id: 1, text: String(format: "%05d", i)) }
        helper.proxy.webSocketClose(id: 1)
        #expect(await eventually { helper.logged("WSCLOSE").count == 1 })
        let expected: [String] = (0..<500).map { String(format: "WSSEND w1 %05d", $0) }
        #expect(helper.logged("WSSEND") == expected)
        #expect(helper.log.last?.hasPrefix("WSCLOSE") == true)
    }

    // MARK: 3.4 Start

    @Test func muteHelperIsAbandoned() async throws {
        let helper = try FakeHelper(raw: """
            #!/usr/bin/perl
            use IO::Socket::UNIX; use Socket;
            my $s = IO::Socket::UNIX->new(Type => SOCK_STREAM, Local => $ARGV[1], Listen => 1); my $c = $s->accept; sleep 12;
            """)
        defer { helper.stop() }
        let start = ContinuousClock.now
        #expect(await helper.proxy.ready(seconds: 1) == false)
        #expect(ContinuousClock.now - start < .seconds(3))
        // The attempt itself ends too, and is not repeated for every request.
        try await Task.sleep(for: .seconds(5.5))
        let again = ContinuousClock.now
        #expect(await helper.proxy.ready(seconds: 1) == false)
        #expect(ContinuousClock.now - again < .milliseconds(500))
    }

    @Test func crashingHelperFailsAtOnce() async throws {
        let helper = try FakeHelper(raw: "#!/bin/sh\nexit 1\n")
        defer { helper.stop() }
        let start = ContinuousClock.now
        #expect(await helper.proxy.ready(seconds: 10) == false)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    /// A helper that closes the connection but is still running: asking a running process for its status raises.
    @Test func lostConnectionToARunningHelper() async throws {
        let helper = try FakeHelper("if ($cmd eq 'REQ') { close($c); sleep(20); exit 0 }")
        defer { helper.stop() }
        await #expect(throws: FingerprintProxy.Error.self) {
            try await helper.proxy.perform(.init(url: URL(string: "http://127.0.0.1:1/")!))
        }
        let pid = try #require(helper.logged("START").first.flatMap { pid_t($0.dropFirst(6)) })
        #expect(await eventually { kill(pid, 0) != 0 }, "the old helper was left running")
        #expect(await eventually(10) { !helper.proxy.isReady })
        try await Task.sleep(for: .seconds(2.5))
        #expect(await helper.proxy.ready(seconds: 5))
    }

    @Test func descriptorsAreReturned() async throws {
        func descriptors() -> Int { (0..<1024).count { fcntl(Int32($0), F_GETFD) >= 0 } }
        let helper = try FakeHelper()
        defer { helper.stop() }
        #expect(await helper.proxy.ready(seconds: 5))
        let before = descriptors()
        for _ in 0..<6 {
            helper.proxy.restart()
            #expect(await helper.proxy.ready(seconds: 5))
        }
        #expect(await eventually { descriptors() <= before + 2 }, "\(before) → \(descriptors())")
    }

    // MARK: 3.6 Wake and path change

    @Test func pathTrigger() {
        func triggers(_ reports: [String?]) -> [Bool] {
            var trigger = FingerprintProxy.PathTrigger()
            return reports.map { trigger.report($0) }
        }
        // The first report is where we are. Coming back counts even unchanged: the old connections may be gone.
        let seen = triggers(["wifi", "wifi", "ethernet", nil, nil, "ethernet", "ethernet"])
        #expect(seen == [false, false, true, false, false, true, false])
        let fromOffline = triggers([nil, "wifi"])
        #expect(fromOffline == [false, true])
    }

    @Test func wakeRestartsTheHelper() async throws {
        let helper = try FakeHelper()
        defer { helper.stop() }
        helper.proxy.observeNetwork()
        #expect(await helper.proxy.ready(seconds: 5))
        try await Task.sleep(for: .milliseconds(500))
        #expect(helper.proxy.isReady, "the first path report is not a change")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await eventually { !helper.proxy.isReady })
        #expect(await helper.proxy.ready(seconds: 5))
        #expect(helper.logged("START").count == 2)
    }

    @Test func networkChangesAreDebounced() async throws {
        let helper = try FakeHelper()
        defer { helper.stop() }
        helper.proxy.restartInterval = .milliseconds(600)
        helper.proxy.networkChanged()
        try await Task.sleep(for: .milliseconds(200))
        #expect(helper.logged("START").isEmpty, "nothing runs: nothing to restart")
        #expect(await helper.proxy.ready(seconds: 5))
        try await Task.sleep(for: .milliseconds(600))
        for _ in 0..<10 {
            helper.proxy.networkChanged()
            _ = await helper.proxy.ready(seconds: 5)
        }
        try await Task.sleep(for: .milliseconds(1500))
        _ = await helper.proxy.ready(seconds: 5)
        // One at once, so that the next request is safe, and one for everything that came right after.
        #expect(helper.logged("START").count == 3)
    }

    @Test func networkChangeFailsWhatIsInFlightOnce() async throws {
        let server = try await CountingServer()
        let helper = try FakeHelper("""
            if ($cmd eq 'REQ' && $rest =~ /next/) { out("RES $id {\\"status\\":204}\\n") }
            if ($cmd eq 'WSOPEN') { out("WSOPENED $id {}\\n") }
            """)
        defer { helper.stop() }
        let network = NetworkProxy(userAgent: "t")
        network.fingerprint = helper.proxy
        let base = "http://127.0.0.1:\(server.port)/"
        _ = try await helper.proxy.webSocketOpen(id: 9, url: URL(string: "ws://127.0.0.1:1/")!, headers: [], protocols: [])
        var closed = 0
        helper.proxy.setWebSocketHandler(id: 9) { if case .error = $0 { closed += 1 } }
        let results = Results()
        for method in ["POST", "GET"] {
            Task { results.add(method, await network.performHTTP(["method": method, "url": base + "held"])["error"] as? String) }
        }
        #expect(await eventually { helper.logged("REQ").count == 2 })
        helper.proxy.networkChanged()
        #expect(await eventually { results.all.count == 2 })
        #expect(results.all.values.allSatisfy { $0 != nil })
        #expect(closed == 1)
        let next = await network.performHTTP(["method": "GET", "url": base + "next"])
        #expect(next["status"] as? Int == 204)
        #expect(helper.logged("START").count == 2)
        #expect(helper.logged("REQ").count == 3)
        #expect(server.requests.isEmpty, "replayed on the other stack: \(server.requests)")
    }

    /// A request still being encoded when the helper is replaced was not sent: it goes to the new one, rather than
    /// to the other stack, whose hello differs.
    @Test func unsentRequestMovesToTheNewHelper() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { out("RES $id {\"status\":204}\n") }"#)
        defer { helper.stop() }
        #expect(await helper.proxy.ready(seconds: 5))
        var request = FingerprintProxy.Request(url: URL(string: "http://127.0.0.1:1/")!)
        request.method = "POST"
        request.body = Data(count: 48 << 20)
        let sending = Task { [request] in try await helper.proxy.perform(request) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(helper.logged("REQ").isEmpty, "too late to prove anything")
        helper.proxy.restart()
        #expect(try await sending.value.head.status == 204)
        #expect(helper.logged("START").count == 2)
        #expect(helper.logged("REQ").count == 1)
    }

    @MainActor final class Results {
        var all: [String: String?] = [:]
        func add(_ key: String, _ value: String?) { all[key] = .some(value) }
    }

    // MARK: 3.7 Replay, cookies, timeouts, ports

    @Test(arguments: ["GET", "HEAD", "POST", "PUT", "DELETE"])
    func onlySafeRequestsAreRepeated(_ method: String) async throws {
        let server = try await CountingServer()
        let helper = try FakeHelper("if ($cmd eq 'REQ') { exit 0 }")
        defer { helper.stop() }
        let network = NetworkProxy(userAgent: "t")
        network.fingerprint = helper.proxy
        #expect(await helper.proxy.ready(seconds: 5))
        let reply = await network.performHTTP(["method": method, "url": "http://127.0.0.1:\(server.port)/"])
        #expect(helper.logged("REQ").count == 1)
        if method == "GET" || method == "HEAD" {
            #expect(reply["status"] as? Int == 200)
            #expect(server.requests.count == 1)
        } else {
            #expect(reply["error"] != nil)
            #expect(server.requests.isEmpty)
        }
    }

    @Test func cookiesStayInTheirDomain() throws {
        let host = try #require(URL(string: "https://a.chat.zalo.me/"))
        for domain in ["a.chat.zalo.me", ".chat.zalo.me", "chat.zalo.me", "ZALO.me", ".zalo.me"] {
            #expect(NetworkProxy.cookie(fromSetCookie: "k=v; Domain=\(domain)", url: host) != nil, "\(domain)")
        }
        for domain in ["other.me", "b.chat.zalo.me", "x.a.chat.zalo.me", "lo.me", "me", ".me", "zalo.me.evil.com", "."] {
            #expect(NetworkProxy.cookie(fromSetCookie: "k=v; Domain=\(domain)", url: host) == nil, "\(domain)")
        }
        let evil = try #require(URL(string: "https://evil.com/"))
        #expect(NetworkProxy.cookie(fromSetCookie: "zpw_sek=x; Domain=.zalo.me", url: evil) == nil)
        let address = try #require(URL(string: "https://10.0.0.1/"))
        #expect(NetworkProxy.cookie(fromSetCookie: "k=v; Domain=0.0.1", url: address) == nil)
        #expect(NetworkProxy.cookie(fromSetCookie: "k=v", url: address) != nil)
    }

    /// The final response of a redirect sets cookies for its own host, not for the one first asked.
    @Test func redirectedCookiesBelongToTheLastHost() async throws {
        let name = "c" + UUID().uuidString.prefix(8)
        let helper = try FakeHelper("""
            if ($cmd eq 'REQ') { out('RES ' . $id . ' {"status":200,"url":"http://last.test/","headers":[["Set-Cookie","\(name)=1"]]}' . "\\n") }
            """)
        defer { helper.stop() }
        let network = NetworkProxy(userAgent: "t")
        network.fingerprint = helper.proxy
        _ = await network.performHTTP(["method": "GET", "url": "http://first.test/"])
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.name == name }
        defer { cookies.forEach(HTTPCookieStorage.shared.deleteCookie) }
        #expect(cookies.map(\.domain) == ["last.test"])
    }

    @Test func timeoutsReachThePage() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { out("ERR $id {\"status\":0,\"error\":\"request: timeout: x\"}\n") }"#)
        defer { helper.stop() }
        let network = NetworkProxy(userAgent: "t")
        network.fingerprint = helper.proxy
        let reply = await network.performHTTP(["method": "GET", "url": "http://127.0.0.1:1/"])
        #expect(reply["timedOut"] as? Bool == true)
        do {
            _ = try await loader(helper).localFile(for: URL(string: "https://127.0.0.1:1/f")!)
            Issue.record("expected a timeout")
        } catch {
            guard case MediaLoader.LoadError.timedOut = error else { Issue.record("\(error)"); return }
        }
    }

    /// Without a timeout from the page there is no total limit: a minute to start (longer for a body on a slow uplink)
    /// and a minute without data. The page's own timeout is kept.
    @Test func timeoutsSentToTheHelper() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { my ($t) = $rest =~ /"timeoutMs":(\d+)/; my ($f) = $rest =~ /"firstByteMs":(\d+)/; my ($i) = $rest =~ /"idleMs":(\d+)/; print $log "LIMITS $t $f $i\n"; out("RES $id {\"status\":200}\n") }"#)
        defer { helper.stop() }
        let network = NetworkProxy(userAgent: "t")
        network.fingerprint = helper.proxy
        let body: [String: Any] = ["kind": "base64", "data": Data(count: 1 << 20).base64EncodedString()]
        for request: [String: Any] in [["timeout": 0], ["timeout": 5000], ["timeout": 0, "body": body], ["timeout": 5000, "body": body], ["timeout": 900_000]] {
            _ = await network.performHTTP(request.merging(["method": "POST", "url": "http://127.0.0.1:1/"]) { a, _ in a })
        }
        #expect(helper.logged("LIMITS").map { String($0.dropFirst(7)) } == ["0 60000 60000", "5000 0 30000", "0 124000 60000", "5000 0 30000", "900000 0 30000"])
    }

    /// Image, file and header-authenticated requests carry the captured identity (`wire-fingerprint.md`), each header once.
    @Test func mediaRequestsCarryTheCapturedIdentity() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { print $log "FULL $rest\n"; out("ERR $id {\"status\":0,\"error\":\"request: timeout\"}\n") }"#)
        defer { helper.stop() }
        let loader = loader(helper), url = URL(string: "https://127.0.0.1:1/a.jpg")!
        _ = try? await loader.data(for: url)
        _ = try? await loader.localFile(for: url)
        _ = try? await loader.downloadWithHeaders(url, headers: ["x-test": "k"], maxBytes: 1000)
        let requests = helper.logged("FULL")
        #expect(requests.count >= 3)
        for line in requests {
            let json = try #require(JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any])
            let headers = try #require(json["headers"] as? [[String]])
            func values(_ name: String) -> [String] { headers.filter { $0[0].lowercased() == name }.map { $0[1] } }
            #expect(values("accept-encoding") == [ClientFingerprint.acceptEncoding])
            #expect(values("user-agent") == [ClientFingerprint.userAgent])
            #expect(values("sec-ch-ua") == [ClientFingerprint.secCHUA])
        }
    }

    /// A helper that answered at first and then hangs is replaced; what it held fails once and is not sent again.
    @Test func hungHelperIsReplaced() async throws {
        let helper = try FakeHelper("""
            if ($cmd eq 'WSOPEN') { out("WSOPENED $id {}\\n") }
            if ($cmd eq 'REQ' && $rest =~ /hang/) { kill 'STOP', $$ }
            elsif ($cmd eq 'REQ') { out("RES $id {\\"status\\":200}\\n") }
            """)
        defer { helper.stop() }
        let proxy = helper.proxy
        proxy.probeInterval = .milliseconds(200)
        proxy.probeTimeout = 0.5
        var socketEnded = false
        _ = try await proxy.webSocketOpen(id: 1, url: URL(string: "ws://h/")!, headers: [], protocols: [])
        proxy.setWebSocketHandler(id: 1) { if case .error = $0 { socketEnded = true } }
        let hung = Task { try await proxy.perform(.init(url: URL(string: "http://h/hang")!)) }
        let result = await Task { await hung.result }.value
        guard case .failure(FingerprintProxy.Error.requestFailed) = result else { Issue.record("\(result)"); return }
        #expect(await eventually { socketEnded })
        let answer = try await proxy.perform(.init(url: URL(string: "http://h/next")!))
        #expect(answer.head.status == 200)
        #expect(helper.logged("START").count == 2)
        #expect(helper.logged("REQ").filter { $0.contains("hang") }.count == 1)
        // The stopped process is really gone, not left behind with its connections.
        let first = try #require(helper.logged("START ").first.flatMap { pid_t($0.dropFirst(6)) })
        #expect(await eventually { kill(first, 0) != 0 })
    }

    /// A helper whose answer to the probe waits behind other traffic is alive.
    @Test func busyHelperIsKept() async throws {
        let helper = try FakeHelper(raw: """
            #!/usr/bin/perl
            use strict; use IO::Socket::UNIX; use Socket; use Time::HiRes 'sleep';
            my $server = IO::Socket::UNIX->new(Type => SOCK_STREAM, Local => $ARGV[1], Listen => 1) or die;
            (my $log = $ARGV[1]) =~ s{/[^/]+$}{/log}; open(my $l, '>>', $log); $l->autoflush(1); print $l "START $$\\n";
            my $c = $server->accept; $c->autoflush(1); my $first = <$c>; print $c "OK 1 fake\\n";
            while (1) { print $c "NOOP x\\n"; sleep(0.05); }
            """)
        defer { helper.stop() }
        helper.proxy.probeInterval = .milliseconds(100)
        helper.proxy.probeTimeout = 0.3
        #expect(await helper.proxy.ready(seconds: 3))
        try await Task.sleep(for: .seconds(2))
        #expect(helper.logged("START").count == 1 && helper.proxy.isReady)
    }

    /// Large uploads wait their turn. Refused, they would go out on the other stack, with Apple's fingerprint.
    @Test func largeUploadsStayOnTheHelper() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { out("RES $id {\"status\":200}\n") }"#)
        defer { helper.stop() }
        let proxy = helper.proxy
        #expect(await proxy.ready(seconds: 5))
        let body = Data(count: 20 << 20)
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    var request = FingerprintProxy.Request(url: URL(string: "http://h/")!)
                    request.method = "POST"
                    request.body = body
                    return try await proxy.perform(request).head.status
                }
            }
            for try await status in group { #expect(status == 200) }
        }
        #expect(helper.logged("REQ").count == 4)
    }

    /// The request after a crash starts a new helper instead of going out on the other stack.
    @Test func requestAfterACrashUsesANewHelper() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ' && $rest =~ /crash/) { exit 1 } elsif ($cmd eq 'REQ') { out("RES $id {\"status\":207}\n") }"#)
        defer { helper.stop() }
        let server = try await CountingServer()
        let network = NetworkProxy(userAgent: "t")
        network.fingerprint = helper.proxy
        _ = await network.performHTTP(["method": "POST", "url": "http://127.0.0.1:1/crash"])
        #expect(await eventually { !helper.proxy.isReady })
        let reply = await network.performHTTP(["method": "POST", "url": "http://127.0.0.1:\(server.port)/"])
        #expect(reply["status"] as? Int == 207)
        #expect(server.requests.isEmpty)
        #expect(helper.logged("START").count == 2)
    }

    /// What identifies the route in use. Interfaces that only exist beside it say nothing about its connections.
    @Test func routeIdentity() {
        let wifi = FingerprintProxy.routeIdentity(interfaces: ["en0"], gateways: ["10.0.0.1"], addresses: ["en0": ["10.0.0.5"]])
        #expect(wifi == FingerprintProxy.routeIdentity(interfaces: ["en0", "en7", "utun3"], gateways: ["10.0.0.1"], addresses: ["en0": ["10.0.0.5"], "en7": ["10.9.0.2"]]))
        #expect(wifi != FingerprintProxy.routeIdentity(interfaces: ["en7", "en0"], gateways: ["10.0.0.1"], addresses: ["en0": ["10.0.0.5"]]))
        #expect(wifi != FingerprintProxy.routeIdentity(interfaces: ["en0"], gateways: ["10.1.0.1"], addresses: ["en0": ["10.0.0.5"]]))
        #expect(wifi != FingerprintProxy.routeIdentity(interfaces: ["en0"], gateways: ["10.0.0.1"], addresses: ["en0": ["10.0.0.9"]]))
        #expect(FingerprintProxy.localAddresses()["lo0"]?.contains("127.0.0.1") == true)
    }

    @Test func networkChangeIsANetworkErrorToTheOfficialClient() {
        let failure = DownloadManager.Failure.from(FingerprintProxy.Error.requestFailed("network changed", status: 0))
        #expect(failure == .net("ERR_CONNECTION_FAILED", 33))
    }

    /// Busy or idle, a helper that answers is left alone.
    @Test func answeringHelperIsKept() async throws {
        let helper = try FakeHelper(#"if ($cmd eq 'REQ') { out("RES $id {\"status\":200}\n") }"#)
        defer { helper.stop() }
        helper.proxy.probeInterval = .milliseconds(50)
        helper.proxy.probeTimeout = 0.5
        for _ in 0..<10 {
            _ = try await helper.proxy.perform(.init(url: URL(string: "http://h/")!))
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(helper.logged("START").count == 1)
    }

    @Test(arguments: [0, 65536, 99999])
    func impossiblePortsAreErrors(_ port: Int) async throws {
        let url = try #require(URL(string: "https://a.zadn.vn:\(port)/x"))
        let addresses = [try #require(IPv4Address("127.0.0.1"))]
        await #expect(throws: PinnedHTTPSClient.ClientError.self) {
            try await PinnedHTTPSClient.get(url, addresses: addresses, timeout: 2)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: PinnedHTTPSClient.ClientError.self) {
            try await PinnedHTTPSClient.download(url, addresses: addresses, to: file, idleTimeout: 2)
        }
    }
}

/// 3.5: sockets belong to the page that opened them. A real web view, so WebKit decides when a page ends.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct PageSocketTests {
    static let opened = "if ($cmd eq 'WSOPEN') { out(\"WSOPENED $id {}\\n\") }"
    static let page = """
        <script>window.s=new WebSocket('wss://127.0.0.1:1/');s.onopen=()=>{window.seen={open:{id:s._id}}}</script>
        """

    private func harness(_ helper: FakeHelper, page: String = page) throws -> HostHarness {
        let harness = try HostHarness(files: ["index.html": page])
        harness.host.network.fingerprint = helper.proxy
        return harness
    }

    private func ids(_ helper: FakeHelper, _ command: String) -> [String] {
        helper.logged(command + " ").map { String($0.split(separator: " ")[1]) }
    }

    @Test(arguments: ["navigation", "crash"])
    func reloadedPageOpensItsFirstSocket(_ how: String) async throws {
        let helper = try FakeHelper(Self.opened)
        defer { helper.stop() }
        let harness = try harness(helper)
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["open"])
        if how == "crash" {
            _ = await harness.host.evaluate("window.seen = {}")
            harness.host.webViewWebContentProcessDidTerminate(harness.host.webView)
            #expect(await eventually(10) { ids(helper, "WSOPEN").count == 2 })
            var seen: [String: Any] = [:]
            for _ in 0..<100 where seen.isEmpty {
                try await Task.sleep(for: .milliseconds(50))
                seen = await harness.host.evaluate("return window.seen || {}") as? [String: Any] ?? [:]
            }
            #expect(!seen.isEmpty, "the new page's socket never opened")
        } else {
            _ = await harness.host.evaluate("window.seen = {}")
            _ = try await harness.load(expecting: ["open"])
        }
        let opens = ids(helper, "WSOPEN")
        #expect(opens.count == 2 && Set(opens).count == 2, "\(opens)")
        #expect(await eventually { ids(helper, "WSCLOSE") == [opens[0]] }, "\(ids(helper, "WSCLOSE"))")
    }

    @Test func twoHostsDoNotShareIds() async throws {
        let helper = try FakeHelper(Self.opened)
        defer { helper.stop() }
        let hosts = [try harness(helper), try harness(helper)]
        defer { hosts.forEach { $0.host.shutdown() } }
        for harness in hosts { _ = try await harness.load(expecting: ["open"]) }
        #expect(Set(ids(helper, "WSOPEN")).count == 2)
    }

    @Test func socketClosedWhileWaitingForTheHelperDoesNotOpen() async throws {
        let helper = try FakeHelper(Self.opened)
        defer { helper.stop() }
        let harness = try harness(helper, page: """
            <script>const s=new WebSocket('wss://127.0.0.1:1/');s.onclose=()=>{window.seen={closed:{}}};s.close()</script>
            """)
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["closed"])
        try await Task.sleep(for: .milliseconds(1500))
        #expect(Set(ids(helper, "WSOPEN")) == Set(ids(helper, "WSCLOSE")))
    }

    /// At once, not when the next page (or the blank one) commits: that may never happen. Blocking the main thread
    /// keeps WebKit from reporting it meanwhile.
    @Test(arguments: ["shutdown", "crash"])
    func endingAPageClosesItsSockets(_ how: String) async throws {
        let helper = try FakeHelper(Self.opened)
        defer { helper.stop() }
        let harness = try harness(helper)
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["open"])
        if how == "shutdown" { harness.host.shutdown() } else { harness.host.webViewWebContentProcessDidTerminate(harness.host.webView) }
        usleep(500_000)
        #expect(ids(helper, "WSCLOSE") == ids(helper, "WSOPEN"))
    }
}
