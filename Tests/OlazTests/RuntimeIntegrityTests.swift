import Foundation
import Network
import Testing
@testable import Olaz

/// A corrupt or tampered `app.asar` must be an error, never a trap: the archive is read at every launch.
@Suite struct AsarBoundsTests {
    private func archive(header: String, payload: String = "payload") throws -> URL {
        let json = Data(header.utf8)
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        let padded = (json.count + 3) & ~3
        let pickle = u32(padded + 4) + u32(json.count) + json + Data(count: padded - json.count)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-bounds-\(UUID()).asar")
        try (u32(4) + u32(pickle.count) + pickle + Data(payload.utf8)).write(to: url)
        return url
    }

    @Test(arguments: [#""offset":"0","size":-1"#, #""offset":"-1","size":1"#, #""offset":"0","size":9223372036854775807"#,
                      #""offset":"9223372036854775807","size":1"#, #""offset":"0","size":8"#, #""offset":"7","size":1"#,
                      #""offset":"1e3","size":1"#, #""offset":"99999999999999999999","size":1"#, #""offset":"0","size":1.5"#,
                      #""offset":"0","size":true"#, #""size":1"#])
    func badEntriesAreNotServed(_ entry: String) throws {
        let asar = try AsarArchive(url: try archive(header: #"{"files":{"a":{\#(entry)}}}"#))
        #expect(asar.read("a") == nil)
    }

    @Test func goodEntriesAreServedToTheLastByte() throws {
        let asar = try AsarArchive(url: try archive(header: #"{"files":{"a":{"offset":"0","size":7},"b":{"offset":"6","size":1},"c":{"offset":"7","size":0}}}"#))
        #expect(asar.read("a") == Data("payload".utf8))
        #expect(asar.read("b") == Data("d".utf8))
        #expect(asar.read("c") == Data())
    }

    @Test func namesCannotLeaveTheArchiveAndUnpackedFilesAreNotRead() throws {
        let url = try archive(header: #"{"files":{"..":{"files":{"x":{"offset":"0","size":1}}},"a/b":{"offset":"0","size":1},"u":{"offset":"0","size":6,"unpacked":true},"":{"offset":"0","size":1}}}"#)
        let unpacked = url.deletingLastPathComponent().appendingPathComponent("app.asar.unpacked", isDirectory: true)
        try? FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: unpacked.appendingPathComponent("u"))
        defer { try? FileManager.default.removeItem(at: unpacked) }
        let asar = try AsarArchive(url: url)
        for path in ["../x", "a/b", "u", ""] { #expect(asar.read(path) == nil, "\(path)") }
    }

    @Test func deepNestingIsRefused() throws {
        func nested(_ depth: Int) -> String {
            String(repeating: #"{"files":{"d":"#, count: depth) + #"{"offset":"0","size":1}"# + String(repeating: "}}", count: depth)
        }
        for depth in [400, 100_000] { #expect(throws: AsarArchive.AsarError.self) { try AsarArchive(url: try archive(header: nested(depth))) } }
        #expect(try AsarArchive(url: try archive(header: nested(20))).read(Array(repeating: "d", count: 20).joined(separator: "/")) != nil)
        // Brackets in names are text.
        let name = String(repeating: #"[{\""#, count: 300)
        #expect(throws: Never.self) { try AsarArchive(url: try archive(header: #"{"files":{"\#(name)":{"offset":"0","size":1}}}"#)) }
    }

    @Test func truncatedHeaders() throws {
        let whole = try Data(contentsOf: archive(header: #"{"files":{"a":{"offset":"0","size":7}}}"#))
        for count in 0..<whole.count - 7 {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-trunc-\(UUID()).asar")
            try whole.prefix(count).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            _ = (try? AsarArchive(url: url))?.read("a")
        }
        var huge = whole
        huge.replaceSubrange(4..<8, with: [0xff, 0xff, 0xff, 0xff])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-huge-\(UUID()).asar")
        try huge.write(to: url)
        #expect((try? AsarArchive(url: url))?.read("a") == nil)
    }
}

/// Only a pinned DMG that is really gone may be replaced by whatever zalo.me offers (no checksum, untested version).
@Suite(.serialized) struct RuntimeFallbackTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// One-response HTTP server on the loopback interface.
    private func serve(_ status: String, body: String) async throws -> (NWListener, URL) {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let reply = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        for _ in 0..<200 where listener.port == nil || listener.port == 0 { try await Task.sleep(for: .milliseconds(10)) }
        return (listener, URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/z.dmg")!)
    }

    private func fallbacks(status: String, body: String, sha256: String?) async throws -> Int {
        let (listener, url) = try await serve(status, body: body)
        defer { listener.cancel() }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-fallback-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let asked = Counter()
        var installer = ZaloRuntimeInstaller(release: .init(version: "0-test", url: url, sha256: sha256), work: work)
        installer.latest = { asked.add(); throw ZaloRuntimeInstaller.Failure(message: "stub") }
        await #expect(throws: (any Error).self) { try await installer.install(into: work.appendingPathComponent("current")) }
        return asked.value
    }

    @Test(arguments: ["404 Not Found", "410 Gone"])
    func goneFallsBack(_ status: String) async throws {
        #expect(try await fallbacks(status: status, body: "", sha256: "00") == 1)
    }

    @Test(arguments: ["500 Internal Server Error", "503 Service Unavailable", "403 Forbidden"])
    func serverErrorsDoNot(_ status: String) async throws {
        #expect(try await fallbacks(status: status, body: "", sha256: "00") == 0)
    }

    @Test func checksumMismatchDoesNot() async throws {
        #expect(try await fallbacks(status: "200 OK", body: "tampered", sha256: String(repeating: "0", count: 64)) == 0)
    }

    @Test func unreachableHostDoesNot() async throws {
        let (listener, url) = try await serve("200 OK", body: "")
        listener.cancel()
        try await Task.sleep(for: .milliseconds(200))
        let asked = Counter()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-fallback-\(UUID())", isDirectory: true)
        var installer = ZaloRuntimeInstaller(release: .init(version: "0-test", url: url, sha256: "00"), work: work)
        installer.latest = { asked.add(); throw ZaloRuntimeInstaller.Failure(message: "stub") }
        await #expect(throws: (any Error).self) { try await installer.install(into: work.appendingPathComponent("current")) }
        #expect(asked.value == 0)
    }

    /// A tool that writes more to stderr than a pipe holds must not hang the install.
    @Test(.timeLimit(.minutes(1))) func chattyToolsDoNotHang() async throws {
        await #expect(throws: (any Error).self) {
            try await ZaloRuntimeInstaller.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' 'x' >&2; exit 3"])
        }
    }
}

@MainActor
@Suite struct HelperAndInstanceTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-helper-\(UUID())", isDirectory: true)

    @Test func unsignedCaptureToolIsNotStarted() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("ZaloCap"), proof = folder.appendingPathComponent("ran")
        try Data("#!/bin/sh\ntouch '\(proof.path)'\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let capture = ScreenCapture(executable: tool, logDirectory: folder.appendingPathComponent("logs"))
        #expect(throws: CallHelperSignature.Failure.self) { try capture.launchIfNeeded() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: proof.path))
        // Validly signed, but by someone else.
        #expect(throws: CallHelperSignature.Failure.self) { try CallHelperSignature.verifyPublisher(of: URL(fileURLWithPath: "/bin/ls")) }
    }

    @Test func secondInstanceIsRefusedAndADeadOneIsNot() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lock = folder.appendingPathComponent("a.lock")
        // Another process takes the lock, says so, and holds it until its input closes.
        let other = Process(), input = Pipe(), output = Pipe()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        other.arguments = ["-e", "use Fcntl ':flock'; open(F,'>>',$ARGV[0]); flock(F,LOCK_EX); $|=1; print 'x'; <STDIN>;", lock.path]
        other.standardInput = input; other.standardOutput = output
        try other.run()
        #expect(output.fileHandleForReading.readData(ofLength: 1) == Data("x".utf8))
        #expect(!InstanceLock.acquire(lock))
        other.terminate(); other.waitUntilExit()
        #expect(InstanceLock.acquire(lock))
        #expect(!InstanceLock.acquire(lock))                                   // and is now held by this process
        #expect(InstanceLock.acquire(folder.appendingPathComponent("no/such/folder.lock")))
    }
}
