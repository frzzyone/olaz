import Foundation

/// Append-only diagnostics file: `~/Library/Application Support/Olaz/logs/engine.log`.
///
/// Records *shapes*, never secrets: IPC channel names with argument types,
/// request method/host/status (no paths, query strings or bodies), the level and
/// script position of renderer console errors, the diagnostics of Olaz's own
/// host scripts, and trusted-device step outcomes.
@MainActor
final class EngineLog {
    static let shared = EngineLog(directory: isTestProcess
        ? FileManager.default.temporaryDirectory.appendingPathComponent("olaz-tests-\(getpid())/logs", isDirectory: true)   // the run's own (TestTemp removes it)
        : ZaloPlatform.defaultUserData.deletingLastPathComponent().appendingPathComponent("logs", isDirectory: true))

    let url: URL
    let writer: Writer
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// `swift test` must not rotate the running app's log out from under it.
    private static var isTestProcess: Bool {
        let process = ProcessInfo.processInfo
        return process.environment["XCTestConfigurationFilePath"] != nil
            || ["xctest", "swiftpm-testing-helper"].contains(process.processName)
            || Bundle.main.bundlePath.hasSuffix(".xctest")
            || NSClassFromString("XCTestCase") != nil
    }

    /// `maxBytes`: the file rotates to `engine.previous.log` when it would grow past this, so a run of weeks keeps
    /// at most twice that on disk.
    init(directory: URL, maxBytes: Int = 8 << 20) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("engine.log")
        writer = Writer(url: url, previous: directory.appendingPathComponent("engine.previous.log"), maxBytes: maxBytes)
        // Keep the previous run for comparison.
        writer.queue.sync { writer.rotate() }
    }

    func write(_ line: String) {
        let text = "\(formatter.string(from: .now)) \(line.prefix(1500))\n"
        writer.append(Data(text.utf8))
    }

    /// Returns once everything written so far is in the file (tests read it back).
    func flush() { writer.queue.sync {} }

    /// The file, confined to `queue`: the callers (the main thread) never wait for the disk.
    final class Writer: @unchecked Sendable {
        let queue = DispatchQueue(label: "app.olaz.engine-log", qos: .utility)
        private let url: URL
        private let previous: URL
        private let maxBytes: Int
        var handle: FileHandle?
        private var size = 0

        init(url: URL, previous: URL, maxBytes: Int) {
            self.url = url
            self.previous = previous
            self.maxBytes = maxBytes
        }

        func append(_ data: Data) {
            queue.async { [self] in
                if size + data.count > maxBytes { rotate() }
                // The throwing call: the legacy `write(_:)` raises an Objective-C exception on a full disk or a closed
                // file, which ends the app. A line that cannot be written is dropped.
                guard (try? handle?.write(contentsOf: data)) != nil else { return }
                size += data.count
            }
        }

        /// On `queue`. A non-empty file becomes the previous one, and a new one is started.
        func rotate() {
            let fm = FileManager.default
            try? handle?.close()
            if let bytes = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, bytes > 0 {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: url, to: previous)
            }
            fm.createFile(atPath: url.path, contents: nil)
            handle = try? FileHandle(forWritingTo: url)
            size = 0
        }
    }

    /// Refusals recorded in this run.
    private(set) var refusals: Set<String> = []

    /// Records that the native bridge refused something, once per run. Both arguments are constants of ours:
    /// never pass a path, URL, origin or anything else the page controls.
    func refused(_ kind: StaticString, _ name: StaticString) {
        let entry = "\(kind) \(name)"
        if refusals.insert(entry).inserted { write("refused: \(entry)") }
    }

    /// An error without the paths that file errors carry in their description.
    static func describe(_ error: Error) -> String {
        switch error {
        case let error as FileSystemBridge.FSError: error.code
        case let error as ZaloBridge.BridgeError: error.message
        default: "\((error as NSError).domain) \((error as NSError).code)"
        }
    }

    /// Whether a bridge call gets a line. The skipped ones are too many to be useful.
    static func logsCall(_ key: String) -> Bool {
        if key.contains("ZLog") || key.hasPrefix("$zelectron.store") || key.hasPrefix("$znode.sqliteHost") { return false }
        return key != "$znode.crypto.hash" && key != "$znode.fs.access"
    }

    /// Argument summary without values or key names (keys can be ids): `(string, object{3}, bytes[512])`.
    static func shape(_ args: [Any]) -> String {
        "(" + args.map { arg -> String in
            switch arg {
            case is String: "string"
            case let n as NSNumber: CFGetTypeID(n) == CFBooleanGetTypeID() ? "bool" : "number"
            case let d as Data: "bytes[\(d.count)]"
            case let a as [Any]: "array[\(a.count)]"
            case let o as [String: Any]: "object{\(o.count)}"
            case is NSNull: "null"
            default: "\(type(of: arg))"
            }
        }.joined(separator: ", ") + ")"
    }
}
