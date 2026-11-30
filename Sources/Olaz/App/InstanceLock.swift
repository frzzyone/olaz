import AppKit

/// One running Olaz per user: an advisory lock the kernel drops when the process ends, however it ends.
enum InstanceLock {
    /// Beside Olaz's folder, not in it: `LegacyMigration` may replace the folder.
    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("app.olaz.mac.lock")
    }

    /// False when another process holds the lock. A lock file that cannot be opened does not keep Olaz from starting.
    static func acquire(_ url: URL = defaultURL) -> Bool {
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }       // kept open for the life of the process
        let held = errno == EWOULDBLOCK
        close(fd)
        return !held
    }

    @MainActor static func activateOther() {
        let mine = ProcessInfo.processInfo.processIdentifier
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "app.olaz.mac")
            .first { $0.processIdentifier != mine }?.activate()
    }
}
