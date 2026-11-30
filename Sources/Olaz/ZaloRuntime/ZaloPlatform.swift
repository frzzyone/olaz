import Foundation
import os

private let platformLog = Logger(subsystem: "app.olaz", category: "platform")

/// Host-side state the bridge exposes to the renderer: data directories, the
/// device identity (`imei`), electron-store files, client constants.
///
/// Olaz keeps its own data directory — it never touches the official
/// app's `~/Library/Application Support/ZaloData`.
@MainActor
final class ZaloPlatform {
    /// Values the Electron main process passes to renderer pages.
    struct ClientIdentity {
        /// `type` query parameter of the macOS client.
        var clientType = ClientFingerprint.clientType
        var clientVersion = ClientFingerprint.defaultClientVersion
    }

    let appVersion: String
    let identity: ClientIdentity
    let userData: URL
    let fileManager = FileManager.default

    init(appVersion: String,
         clientVersion: String = ClientFingerprint.defaultClientVersion,
         userData: URL = ZaloPlatform.defaultUserData) {
        self.appVersion = appVersion
        self.identity = ClientIdentity(clientType: ClientFingerprint.clientType, clientVersion: clientVersion)
        self.userData = userData
        try? fileManager.createDirectory(at: userData, withIntermediateDirectories: true)
    }

    nonisolated static var defaultUserData: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Olaz/ZaloData", isDirectory: true)
    }

    /// Stable per-install device id (the official client calls it `imei`).
    var imei: String {
        let key = "olaz.imei"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let fresh = UUID().uuidString.lowercased()
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    /// Electron `app.getPath(name)`.
    func path(_ name: String) -> String {
        let fm = fileManager
        switch name {
        case "userData", "appData":
            return userData.path
        case "temp":
            return fm.temporaryDirectory.appendingPathComponent("Olaz").path
        case "home":
            return fm.homeDirectoryForCurrentUser.path
        case "downloads":
            return fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
        case "documents":
            return fm.urls(for: .documentDirectory, in: .userDomainMask)[0].path
        case "desktop":
            return fm.urls(for: .desktopDirectory, in: .userDomainMask)[0].path
        case "pictures":
            return fm.urls(for: .picturesDirectory, in: .userDomainMask)[0].path
        case "logs":
            return userData.appendingPathComponent("logs").path
        default:
            platformLog.notice("getPath(\(name, privacy: .public)) → userData")
            return userData.path
        }
    }

    // MARK: electron-store files (<userData>/<name>.json)

    func storeURL(_ name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        return userData.appendingPathComponent("\(safe).json")
    }

    func readStore(_ name: String) -> [String: Any] {
        (try? loadStore(name)) ?? [:]
    }

    struct UnreadableStore: LocalizedError {
        let name: String
        var errorDescription: String? { "EIO: store \(name) cannot be read" }
    }

    /// `[:]` for a store that does not exist yet (or is empty). A file that is there but cannot be read or parsed
    /// throws: read as empty, the next update would write back only its own key and drop everything else in the file.
    func loadStore(_ name: String) throws -> [String: Any] {
        let url = storeURL(name)
        guard fileManager.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { throw UnreadableStore(name: name) }
        if data.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UnreadableStore(name: name) }
        return object
    }

    /// Read-modify-write of the file as it is now; refused when the file cannot be read (see `loadStore`).
    @discardableResult
    func updateStore(_ name: String, _ change: (inout [String: Any]) throws -> Void) throws -> [String: Any] {
        var store = try loadStore(name)
        try change(&store)
        try writeStore(name, store)
        return store
    }

    /// One change of a page's electron-store (local-modules.js): `["set", "a.b", value]`, `["delete", "a.b"]`,
    /// `["replace", {…}]`, `["clear"]`. Keys are dot paths, as in electron-store.
    static func apply(_ change: [Any], to store: inout [String: Any]) {
        let path = (change.count > 1 ? change[1] as? String : nil)?.components(separatedBy: ".") ?? []
        switch change.first as? String {
        case "set" where change.count > 2 && !path.isEmpty: set(change[2], at: path[...], in: &store)
        case "delete" where !path.isEmpty: set(nil, at: path[...], in: &store)
        case "replace": store = (change.count > 1 ? change[1] as? [String: Any] : nil) ?? [:]
        case "clear": store = [:]
        default: break
        }
    }

    /// nil deletes; a delete does not create the objects on the way, a set does (replacing what is not an object).
    private static func set(_ value: Any?, at path: ArraySlice<String>, in object: inout [String: Any]) {
        guard let key = path.first else { return }
        if path.count == 1 { object[key] = value; return }
        guard var child = object[key] as? [String: Any] ?? (value == nil ? nil : [:]) else { return }
        set(value, at: path.dropFirst(), in: &child)
        object[key] = child
    }

    func writeStore(_ name: String, _ object: [String: Any]) throws {
        // Bytes or NaN from the page: `JSONSerialization` raises an Objective-C exception on them instead of throwing.
        guard JSONSerialization.isValidJSONObject(object) else { throw ZaloBridge.BridgeError(message: "store \(name): value is not JSON") }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: storeURL(name), options: .atomic)
    }

    /// Folders the renderer may change. Zalo saves received files under the user's Downloads folder by default.
    var writableRoots: [String] { [userData.path, path("temp"), path("downloads")] }

    /// Folders the renderer may read: also screenshots waiting to be sent, our caches, the installed runtime, and the media
    /// a migrated SwiftZalo database still points at. (Files the user picks reach the page as WebKit `File`s, not paths.)
    var readableRoots: [String] {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Olaz", isDirectory: true)
        return writableRoots + [ScreenCapture.directory.path, caches.path, ZaloRuntime.current.path] + MediaLoader.legacyLocalRoots
    }

    func isWritable(_ path: String) -> Bool { Self.contains(path, in: writableRoots) }
    func isReadable(_ path: String) -> Bool { Self.contains(path, in: readableRoots) }

    /// Symlinks are resolved on both sides first: a link inside an allowed folder must not lead out of it.
    private static func contains(_ path: String, in roots: [String]) -> Bool {
        // After a link, the kernel resolves `..` from the link's target; resolving it by name would check another path.
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return false }
        let resolved = canonical(path)
        return roots.map(canonical).contains { resolved == $0 || resolved.hasPrefix($0 + "/") }
    }

    /// The longest existing ancestor is resolved; components that do not exist yet cannot be links.
    private static func canonical(_ path: String) -> String {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        var rest: [String] = []
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
            rest.insert(url.lastPathComponent, at: 0)
            url = url.deletingLastPathComponent()
        }
        var resolved = url.resolvingSymlinksInPath()
        for part in rest { resolved.appendPathComponent(part) }
        return resolved.standardizedFileURL.path
    }
}
