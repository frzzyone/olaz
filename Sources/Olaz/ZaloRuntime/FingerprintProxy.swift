import AppKit
import Network
import os

private let fpLog = Logger(subsystem: "app.olaz", category: "fingerprint")

/// Performs Olaz's network requests through `olaz-fingerprint-helper`, so that the TLS and
/// HTTP/2 fingerprints of every connection are Chromium 108's — the official Zalo PC client's
/// (Electron 22.3.9) — instead of Apple's. See `FingerprintHelper/` and
/// `reanalysis/wire-fingerprint.md`.
///
/// The helper is a child process speaking the protocol documented in
/// `FingerprintHelper/protocol.go` over a unix socket. Callers fall back to the URLSession
/// paths only on `.unavailable`/`.connectionLost`; an upstream failure (timeout, HTTP error)
/// is a real result and is reported, not retried on the other stack — a retry that switched
/// fingerprint would be exactly what this class exists to avoid.
@MainActor
final class FingerprintProxy {
    static let shared: FingerprintProxy = {
        let proxy = FingerprintProxy()
        proxy.observeNetwork()
        return proxy
    }()

    struct Request {
        var method = "GET"
        var url: URL
        /// Sent in this order (Chromium sends JS-set headers before its own defaults).
        var headers: [(String, String)] = []
        var body: Data?
        var timeoutMs = 0
        var stream = false
        var follow = true
        var maxBytes: Int64 = 0
        var idleMs = 30_000
        var firstByteMs = 0
    }

    struct ResponseHead {
        var status: Int
        var statusText: String
        var headers: [(String, String)]
        var url: String
    }

    struct Response {
        var head: ResponseHead
        var body: Data
    }

    enum WSEvent {
        case text(String)
        case binary(Data)
        case closed(code: Int, reason: String)
        case error(String)
    }

    enum Error: Swift.Error {
        /// The helper is not running (and could not be started). Fall back.
        case unavailable(String)
        /// The socket died mid-request. Fall back for this request.
        case connectionLost(String)
        /// The upstream request itself failed — a real result, do not fall back.
        case requestFailed(String, status: Int)
        case tooLarge
    }

    private enum State {
        case idle
        case starting(Task<Connection?, Never>)
        case ready(Connection)
        case failed(String, retryAt: Date)
    }

    private var state: State = .idle
    private var process: Process?
    private var restartAttempts = 0
    private var lastCrash = Date.distantPast
    /// Events for open websockets, by session id ("w<NetworkProxy id>").
    private var webSocketHandlers: [String: ((WSEvent) -> Void)] = [:]

    private let helperOverride: URL?
    private let socketDirectoryOverride: URL?

    /// The app uses `shared`; tests run their own with a stand-in helper.
    init(helper: URL? = nil, socketDirectory: URL? = nil) {
        helperOverride = helper
        socketDirectoryOverride = socketDirectory
    }

    // MARK: Lifecycle

    /// Starts the helper now if it is not running; call early (engine boot) so the first
    /// request does not wait for it.
    func warmUp() {
        Task { _ = await connection() }
    }

    private var helperURL: URL? {
        var candidates: [URL] = []
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("olaz-fingerprint-helper"))
        }
        // Dev runs (`swift run`): the binary the build script leaves in the repo.
        candidates.append(URL(fileURLWithPath: #filePath) // …/Sources/Olaz/ZaloRuntime/FingerprintProxy.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("FingerprintHelper/build/olaz-fingerprint-helper"))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func connection() async -> Connection? {
        switch state {
        case .ready(let connection):
            return connection
        case .starting(let task):
            return await task.value
        case .failed(_, let retryAt) where retryAt > Date():
            return nil
        case .idle, .failed:
            let task = Task { await start() }
            state = .starting(task)
            let connection = await task.value
            if case .starting = state {
                if let connection, !connection.isClosed { // it may have died since; that report was ignored
                    state = .ready(connection)
                    watch(connection)
                } else {
                    restartAttempts += 1
                    state = .failed("start failed", retryAt: Date().addingTimeInterval(retryDelay()))
                }
            }
            return connection
        }
    }

    private func retryDelay() -> TimeInterval {
        min(60, pow(2, Double(min(restartAttempts, 6))))
    }

    private func start() async -> Connection? {
        guard let helper = helperOverride ?? helperURL else {
            fpLog.notice("fingerprint helper not bundled — requests use URLSession")
            return nil
        }
        let socketDirectory = socketDirectoryOverride
            ?? ZaloPlatform.defaultUserData.deletingLastPathComponent() // …/Olaz/ZaloData → …/Olaz
        try? FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true)
        sweepStaleSockets(in: socketDirectory)
        let socketPath = socketDirectory
            .appendingPathComponent("fp-helper-\(Int(ProcessInfo.processInfo.processIdentifier))-\(UUID().uuidString.prefix(8)).sock")
            .path

        let process = Process()
        process.executableURL = helper
        process.arguments = ["-socket", socketPath]
        // The helper outlives requests and must never inherit (or hold open) our own
        // stdout: a `swift test`/`swift run` pipe would wait for it forever.
        process.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let stderrTail = OSAllocatedUnfairLock(initialState: [String]())
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { // the helper ended
                handle.readabilityHandler = nil
                try? handle.close()
                return
            }
            let text = String(data: data, encoding: .utf8) ?? ""
            stderrTail.withLock { tail in
                tail.append(contentsOf: text.split(separator: "\n").map(String.init).suffix(3))
                if tail.count > 6 { tail.removeFirst(tail.count - 6) }
            }
        }
        do {
            try process.run()
        } catch {
            fpLog.error("fingerprint helper spawn failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        self.process = process

        for _ in 0..<50 where process.isRunning && !FileManager.default.fileExists(atPath: socketPath) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard FileManager.default.fileExists(atPath: socketPath), process.isRunning else {
            fpLog.error("fingerprint helper socket never appeared")
            process.terminate()
            return nil
        }
        guard let connection = Connection(path: socketPath) else {
            fpLog.error("fingerprint helper connect failed")
            process.terminate()
            return nil
        }
        connection.onFrame = { [weak self, weak connection] frame in
            guard let self else { return }
            switch frame {
            case .closed:
                self.connectionEnded(connection, process, stderrTail: stderrTail.withLock { $0 })
            case .wsEvent(let session, let event):
                self.handleWebSocketEvent(session, event)
            }
        }
        connection.startReading()
        let profile: String
        do {
            profile = try await withTimeout(seconds: 5) { try await connection.expectHello() }
        } catch {
            fpLog.error("fingerprint helper handshake failed: \(error.localizedDescription, privacy: .public)")
            connection.close()
            process.terminate()
            return nil
        }
        restartAttempts = 0
        fpLog.info("fingerprint helper ready (\(profile, privacy: .public))")
        return connection
    }

    private func connectionEnded(_ ended: Connection?, _ process: Process, stderrTail: [String]) {
        // Without its connection a helper is of no use. One that stopped answering does not exit by itself.
        if process.isRunning { process.terminate() }
        // Already replaced (`restart`), stopped, or still starting (`start` reports that).
        guard case .ready(let current) = state, current === ended else { return }
        let status = process.isRunning ? "running" : "\(process.terminationStatus)" // raises while running
        fpLog.error("fingerprint helper exited (status \(status, privacy: .public)) \(stderrTail.joined(separator: " | "), privacy: .public)")
        // The next request starts it again: until then requests would go out on the other stack. One that keeps dying is
        // given time.
        if Date().timeIntervalSince(lastCrash) > 30 {
            state = .idle
        } else {
            state = .failed("helper exited", retryAt: Date().addingTimeInterval(retryDelay()))
            restartAttempts += 1
        }
        lastCrash = Date()
        self.process = nil
        failSockets("helper exited")
    }

    private func failSockets(_ reason: String) {
        let handlers = webSocketHandlers.values
        webSocketHandlers.removeAll()
        for handler in handlers { handler(.error(reason)) }
    }

    // MARK: Wake and path change

    /// Which network reports mean that the connections made before are suspect.
    struct PathTrigger {
        private var last: String??

        /// `path` describes a usable path, nil means there is none. The first report is where we are. Coming back
        /// counts even when the path looks the same: the other end may have dropped us meanwhile.
        mutating func report(_ path: String?) -> Bool {
            defer { last = .some(path) }
            guard let last else { return false }
            return path != nil && path != last
        }
    }

    nonisolated static func routeIdentity(interfaces: [String], gateways: [String], addresses: [String: [String]]) -> String {
        let primary = interfaces.first ?? ""
        return ([primary] + gateways + (addresses[primary] ?? []).sorted()).joined(separator: " ")
    }

    /// IPv4 only: IPv6 privacy addresses rotate while connections made from the old one go on.
    nonisolated static func localAddresses() -> [String: [String]] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [:] }
        defer { freeifaddrs(list) }
        var found: [String: [String]] = [:]
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found[String(cString: entry.ifa_name), default: []].append(String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        }
        return found
    }

    private var pathTrigger = PathTrigger()
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var cooldown: Task<Void, Never>?
    private var changedDuringCooldown = false
    var restartInterval: Duration = .seconds(2)
    var probeInterval: Duration = .seconds(15)
    var probeTimeout = 10.0

    func observeNetwork() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkChanged() }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let usable = path.status == .satisfied
                ? Self.routeIdentity(interfaces: path.availableInterfaces.map(\.name), gateways: path.gateways.map { "\($0)" },
                                     addresses: Self.localAddresses()) : nil
            MainActor.assumeIsolated {
                guard let self, self.pathTrigger.report(usable) else { return }
                self.networkChanged()
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
    }

    /// Restarts at once, so that the next request is already safe, then at most once per interval: a wake or a switch
    /// comes as a burst of reports.
    func networkChanged() {
        guard cooldown == nil else {
            changedDuringCooldown = true
            return
        }
        restart()
        cooldown = Task { [weak self, restartInterval] in
            try? await Task.sleep(for: restartInterval)
            guard let self else { return }
            cooldown = nil
            if changedDuringCooldown {
                changedDuringCooldown = false
                networkChanged()
            }
        }
    }

    /// Replaces the helper and, with it, every upstream connection: HTTP/2 connections to a dead path look alive until
    /// TCP gives up, and probing them with PINGs would change the fingerprint. What is in flight fails, like Chromium's
    /// ERR_NETWORK_CHANGED, and is not retried here. The next request starts the new helper.
    func restart(because reason: String = "network changed") {
        guard case .ready(let connection) = state else { return }
        fpLog.notice("fingerprint helper restarts: \(reason, privacy: .public)")
        state = .idle
        process?.terminate()
        process = nil
        connection.close(failing: .requestFailed(reason, status: 0))
        failSockets(reason)
    }

    /// A helper that hangs still holds its socket open, so nothing else would ever notice.
    private func watch(_ connection: Connection) {
        Task { [weak self, weak connection] in
            while let interval = self?.probeInterval {
                try? await Task.sleep(for: interval)
                guard let self, let connection, isCurrent(connection) else { return }
                let before = connection.received.withLock { $0 }
                let answered = (try? await withTimeout(seconds: probeTimeout) { try await connection.expectHello() }) != nil
                guard isCurrent(connection) else { return }
                if !answered, connection.received.withLock({ $0 }) == before {
                    fpLog.error("fingerprint helper stopped answering")
                    // A stopped process does not act on SIGTERM.
                    if let process { kill(process.processIdentifier, SIGKILL) }
                    restart(because: "helper stopped answering")
                    return
                }
            }
        }
    }

    private func isCurrent(_ connection: Connection) -> Bool {
        if case .ready(let current) = state { return current === connection }
        return false
    }

    private func sweepStaleSockets(in directory: URL) {
        let fm = FileManager.default
        let stale = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in stale where name.hasPrefix("fp-helper-") && name.hasSuffix(".sock") {
            let pid = name.dropFirst("fp-helper-".count).prefix { $0.isNumber }
            if let pid = Int(pid), pid > 0, kill(pid_t(pid), 0) != 0 {
                try? fm.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// Ready right now (does not start anything).
    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    /// Waits for readiness (starting the helper if needed) for at most `seconds`.
    func ready(seconds: Double) async -> Bool {
        guard let connection = try? await withTimeout(seconds: seconds, { await self.connection() }) else { return false }
        return connection.helloReceived.withLock { $0 }
    }

    // MARK: Requests

    /// A complete (non-streaming) request. Throws `.unavailable`/`.connectionLost` when the
    /// helper cannot serve it (fall back), `.requestFailed` when the upstream failed (do not).
    func perform(_ request: Request) async throws -> Response {
        let id = UUID().uuidString
        return try await onLiveConnection { connection in
            try await withTaskCancellationHandler {
                try await connection.perform(request, id: id)
            } onCancel: {
                connection.cancel(id)
            }
        }
    }

    /// A streaming request: the response head and the body stream (or a complete response
    /// when the helper did not stream — its no-redirect answer to a 3xx). Cancelling the
    /// consuming task cancels the upstream transfer.
    func stream(_ request: Request) async throws -> StreamStart {
        var streaming = request
        streaming.stream = true
        return try await onLiveConnection { [streaming] in try await $0.stream(streaming, id: UUID().uuidString) }
    }

    /// `.unavailable` from a connection that has closed means that nothing was sent: after a restart the new helper
    /// takes the request.
    private func onLiveConnection<T>(_ body: (Connection) async throws -> T) async throws -> T {
        let connection = try await liveConnection()
        do {
            return try await body(connection)
        } catch Error.unavailable where connection.isClosed {
            return try await body(try await liveConnection())
        }
    }

    private func liveConnection() async throws -> Connection {
        guard let connection = await connection() else {
            throw Error.unavailable("helper not running")
        }
        return connection
    }

    // MARK: WebSockets

    func webSocketOpen(id: Int, url: URL, headers: [(String, String)], protocols: [String]) async throws -> String {
        try await onLiveConnection {
            try await $0.webSocketOpen(session: "w\(id)", url: url, headers: headers, protocols: protocols)
        }
    }

    func webSocketSend(id: Int, text: String) {
        guard case .ready(let connection) = state else { return }
        connection.webSocketSend(session: "w\(id)", kind: "text", payload: Data(text.utf8))
    }

    func webSocketSend(id: Int, data: Data) {
        guard case .ready(let connection) = state else { return }
        connection.webSocketSend(session: "w\(id)", kind: "binary", payload: data)
    }

    func webSocketClose(id: Int, code: Int = 1000) {
        guard case .ready(let connection) = state else { return }
        connection.webSocketClose(session: "w\(id)", code: code)
    }

    func closeAllWebSockets() {
        for id in webSocketHandlers.keys.compactMap({ Int($0.dropFirst()) }) {
            webSocketClose(id: id)
        }
    }

    /// Registers the event handler for a websocket the caller is about to open with `id`.
    func setWebSocketHandler(id: Int, handler: @escaping ((WSEvent) -> Void)) {
        webSocketHandlers["w\(id)"] = handler
    }

    func removeWebSocketHandler(id: Int) {
        webSocketHandlers["w\(id)"] = nil
    }

    private func handleWebSocketEvent(_ session: String, _ event: WSEvent) {
        webSocketHandlers[session]?(event)
        switch event {
        case .closed, .error:
            webSocketHandlers[session] = nil
        default:
            break
        }
    }

    // MARK: Shutdown

    func shutdown() {
        if case .ready(let connection) = state { connection.close() }
        state = .failed("shut down", retryAt: .distantFuture)
        process?.terminate()
        process = nil
    }

    // MARK: Timeout helper

    /// Not a task group, which would wait for `body` even when it ignores cancellation (a helper that never answers).
    private func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Swift.Error>) in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<T, Swift.Error>?>(initialState: continuation)
            let finish: @Sendable (Result<T, Swift.Error>) -> Void = { result in
                waiting.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }?.resume(with: result)
            }
            let timer = Task {
                try await Task.sleep(for: .seconds(seconds))
                finish(.failure(Error.unavailable("timeout")))
            }
            Task {
                do { finish(.success(try await body())) } catch { finish(.failure(error)) }
                timer.cancel()
            }
        }
    }
}
