import Foundation

/// The run's temporary files, in one folder that goes when the test process ends. Foundation ignores `TMPDIR`, so this is
/// the only way to keep them out of the user's temp folder. A folder of a run that crashed goes with the next run.
/// Unix sockets stay in the system folder: their path must fit in 103 bytes.
enum TestTemp {
    static let root: URL = {
        let fm = FileManager.default, system = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: system.path)) ?? [] where name.hasPrefix("olaz-tests-") {
            if let pid = Int32(name.dropFirst(11)), kill(pid, 0) != 0, errno == ESRCH { try? fm.removeItem(at: system.appendingPathComponent(name)) }
        }
        let url = system.appendingPathComponent("olaz-tests-\(getpid())", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestTemp.root) }
        return url
    }()
}
