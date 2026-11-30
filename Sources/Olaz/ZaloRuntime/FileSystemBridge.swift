import Foundation

/// `$znode.fs`, `$znode.fsPromise`, `$znode.fsExtra` — the Node file APIs the
/// preload exposed (member list taken from the live client). Reads and writes are confined
/// to `ZaloPlatform.readableRoots` / `writableRoots`; errors carry Node codes (`ENOENT`…).
@MainActor
enum FileSystemBridge {
    struct FSError: LocalizedError {
        let code: String
        let path: String
        var errorDescription: String? { "\(code): \(path)" }
    }

    static func install(on bridge: ZaloBridge, platform: ZaloPlatform) {
        let fm = platform.fileManager

        // Both checks resolve symlinks (`ZaloPlatform`). A refused path looks absent to exists/stat/readdir (ENOENT);
        // reading or changing it is EACCES.
        func writable(_ path: String, _ api: StaticString) throws -> String {
            guard platform.isWritable(path) else {
                EngineLog.shared.refused("file", api)
                throw FSError(code: "EACCES", path: path)
            }
            return path
        }
        func readable(_ path: String, _ api: StaticString) -> Bool {
            if platform.isReadable(path) { return true }
            EngineLog.shared.refused("file", api)
            return false
        }
        func exists(_ path: String, _ api: StaticString = "exists") -> Bool { readable(path, api) && fm.fileExists(atPath: path) }
        func requireExists(_ path: String, _ api: StaticString) throws -> String {
            guard exists(path, api) else { throw FSError(code: "ENOENT", path: path) }
            return path
        }
        func requireReadable(_ path: String, _ api: StaticString) throws -> String {
            guard readable(path, api) else { throw FSError(code: "EACCES", path: path) }
            return try requireExists(path, api)
        }

        /// Node `fs.Stats`-shaped object; methods are rebuilt in JS (`local-modules.js`).
        func stat(_ path: String) throws -> [String: Any] {
            let attrs = try fm.attributesOfItem(atPath: try requireExists(path, "stat"))
            let type = attrs[.type] as? FileAttributeType
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs[.modificationDate] as? Date ?? .distantPast).timeIntervalSince1970 * 1000
            let birth = (attrs[.creationDate] as? Date ?? .distantPast).timeIntervalSince1970 * 1000
            return [
                "__stats": true,
                "size": size,
                "mode": (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0,
                "mtimeMs": mtime, "ctimeMs": mtime, "atimeMs": mtime, "birthtimeMs": birth,
                "isFile": type == .typeRegular,
                "isDirectory": type == .typeDirectory,
                "isSymbolicLink": type == .typeSymbolicLink,
            ]
        }
        func mkdir(_ path: String, recursive: Bool) throws {
            var isDir: ObjCBool = false
            // fs-extra ensureDir / mkdir -p: an existing directory is success.
            if recursive, readable(path, "mkdir"), fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return }
            try fm.createDirectory(atPath: try writable(path, "mkdir"), withIntermediateDirectories: recursive)
        }
        func remove(_ path: String) throws {
            if exists(path, "remove") { try fm.removeItem(atPath: try writable(path, "remove")) }
        }
        func readdir(_ path: String) throws -> [String] {
            try fm.contentsOfDirectory(atPath: try requireExists(path, "readdir")).sorted()
        }
        /// Both ends are checked before anything changes: a refused call must leave the destination alone.
        /// Replacing an item with itself, its own child or its own parent would destroy part of the source first.
        func replace(_ to: String, with source: String, perform: (String, String) throws -> Void) throws {
            let resolved = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
            let target = URL(fileURLWithPath: to).resolvingSymlinksInPath().path
            if resolved == target { return }
            if resolved.hasPrefix(target + "/") || target.hasPrefix(resolved + "/") { throw FSError(code: "EINVAL", path: to) }
            if fm.fileExists(atPath: to) { try fm.removeItem(atPath: to) }
            try perform(source, to)
        }
        func move(_ from: String, _ to: String) throws {
            let target = try writable(to, "move")
            // The source goes away, so it must be writable too.
            let source = try requireExists(try writable(from, "move"), "move")
            try replace(target, with: source) { try fm.moveItem(atPath: $0, toPath: $1) }
        }
        func copy(_ from: String, _ to: String) throws {
            let target = try writable(to, "copy")
            let source = try requireReadable(from, "copy")
            try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try replace(target, with: source) { try fm.copyItem(atPath: $0, toPath: $1) }
        }
        func recursive(_ options: Any?) -> Bool {
            ((options as? [String: Any])?["recursive"] as? NSNumber)?.boolValue ?? false
        }

        // Each operation is available as async (callback/promise) and, where Node has one, *Sync.
        func both(_ names: [String], sync syncNames: [String] = [], _ body: @escaping ZaloBridge.SyncHandler) {
            for name in names { bridge.async(name) { args in try body(args) } }
            for name in syncNames { bridge.sync(name, body) }
        }

        both(["$znode.fs.access", "$znode.fsPromise.access"], sync: ["$znode.fs.accessSync"]) { args in
            _ = try requireExists(args.string(0) ?? "", "access")
            return nil
        }
        // Node's legacy fs.exists(path, cb) calls back with a bare boolean.
        bridge.sync("$znode.fs.existsSync") { args in exists(args.string(0) ?? "") }
        bridge.sync("$znode.fsExtra.existsSync") { args in exists(args.string(0) ?? "") }
        bridge.async("$znode.fsExtra.pathExists") { args in exists(args.string(0) ?? "") }
        both(["$znode.fs.stat", "$znode.fs.lstat", "$znode.fsPromise.stat", "$znode.fsPromise.lstat"],
             sync: ["$znode.fs.statSync", "$znode.fsExtra.statSync"]) { args in try stat(args.string(0) ?? "") }
        both(["$znode.fs.mkdir", "$znode.fsPromise.mkdir"], sync: ["$znode.fs.mkdirSync"]) { args in
            try mkdir(args.string(0) ?? "", recursive: recursive(args.count > 1 ? args[1] : nil))
            return nil
        }
        both(["$znode.fsExtra.ensureDir"], sync: ["$znode.fsExtra.ensureDirSync"]) { args in
            try mkdir(args.string(0) ?? "", recursive: true)
            return nil
        }
        both(["$znode.fs.readdir", "$znode.fsPromise.readdir"], sync: ["$znode.fs.readdirSync"]) { args in
            try readdir(args.string(0) ?? "")
        }
        both(["$znode.fs.unlink", "$znode.fsPromise.unlink", "$znode.fs.rmdir", "$znode.fsPromise.rmdir",
              "$znode.fsPromise.rm", "$znode.fsExtra.remove"],
             sync: ["$znode.fs.unlinkSync", "$znode.fsExtra.removeSync"]) { args in
            try remove(args.string(0) ?? "")
            return nil
        }
        both(["$znode.fsExtra.move", "$znode.fsExtra.rename"], sync: ["$znode.fsExtra.renameSync"]) { args in
            try move(args.string(0) ?? "", args.string(1) ?? "")
            return nil
        }
        both(["$znode.fsExtra.copy"], sync: ["$znode.fsExtra.copySync"]) { args in
            try copy(args.string(0) ?? "", args.string(1) ?? "")
            return nil
        }
        both(["$znode.fs.link", "$znode.fsPromise.link"]) { args in
            // The link is the same file under another name: changing one changes both, so the source must be writable.
            try fm.linkItem(atPath: try requireExists(try writable(args.string(0) ?? "", "link"), "link"), toPath: try writable(args.string(1) ?? "", "link"))
            return nil
        }
        bridge.async("$znode.fs.exists") { args in exists(args.string(0) ?? "") }
        // rimraf v3 (`rimraf(path, cb(err))`): recursive delete, a missing path is success. Used when a deleted photo's cached copies
        // under ZaloDownloads/resource go, and by the resource / temp-folder cleanups. Paths are taken literally (no glob expansion).
        bridge.async("$znode.rimraf") { args in
            try remove(args.string(0) ?? "")
            return nil
        }

        // nativelibs.fileUtilities().detectHardlinksAsync(file, dir) → the paths under `dir` that are hard links of `file` (itself included
        // when it is there). The media cleanup asks it before removing a cached copy that may be shared with another resource.
        bridge.async("$znode.nativelibs.fileUtilitiesAddon.detectHardlinksAsync") { args in
            let file = args.string(0) ?? "", scope = args.string(1) ?? ""
            // Outside the readable roots: "not shared" (the official callers' answer for a missing file).
            guard readable(file, "detectHardlinks"), readable(scope, "detectHardlinks") else { return [String]() }
            return try await Task.detached(priority: .utility) { try FileSystemBridge.hardlinks(of: file, under: scope) }.value
        }

        // nativelibs.fileUtils().getDiskUsage(path) — synchronous volume stats.
        bridge.sync("$znode.nativelibs.fileUtilsAddon.getDiskUsage") { args in
            // Elsewhere the startup volume answers, so the call does not tell which paths exist.
            let path = args.string(0) ?? "/"
            let url = URL(fileURLWithPath: platform.isReadable(path) ? path : "/")
            let values = try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                                          .volumeAvailableCapacityForImportantUsageKey])
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let available = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
            return ["total": total, "free": available, "available": available, "used": max(0, total - available)]
        }

        // Whole-file helpers used across $zFileManager.
        bridge.async("$znode.fs.readFile") { args in
            let path = try requireReadable(args.string(0) ?? "", "readFile")
            let data = fm.contents(atPath: path) ?? Data()
            let encoding = args.string(1) ?? args.dict(1)?["encoding"] as? String
            return encoding == nil ? data : String(decoding: data, as: UTF8.self)
        }
        bridge.async("$znode.fs.writeFile") { args in
            let path = try writable(args.string(0) ?? "", "writeFile")
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try (args.data(1) ?? Data()).write(to: URL(fileURLWithPath: path), options: .atomic)
            return nil
        }
    }

    /// Hard links of `file` under `scope` (same device and inode). A missing file, or one with a single link, has none: the official callers
    /// treat both as "not shared". The walk is bounded so a huge resource folder cannot stall a cleanup.
    nonisolated static func hardlinks(of file: String, under scope: String, limit: Int = 200_000) throws -> [String] {
        var target = stat()
        guard !file.isEmpty, lstat(file, &target) == 0, target.st_nlink > 1, !scope.isEmpty,
              let walker = FileManager.default.enumerator(atPath: scope) else { return [] }
        let root = (scope as NSString).standardizingPath
        var links: [String] = []
        var seen = 0
        while let relative = walker.nextObject() as? String, seen < limit {
            seen += 1
            let path = (root as NSString).appendingPathComponent(relative)
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            if info.st_ino == target.st_ino, info.st_dev == target.st_dev { links.append(path) }
        }
        return links
    }
}
