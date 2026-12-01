import Foundation
import Testing
@testable import Olaz

@MainActor
@Suite(.serialized)
struct RendererFileAccessTests {
    let fm = FileManager.default
    let base: URL        // outside every allowed folder
    let platform: ZaloPlatform
    let bridge = ZaloBridge()

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-files-\(UUID())", isDirectory: true)
        platform = ZaloPlatform(appVersion: "0", userData: base.appendingPathComponent("data", isDirectory: true))
        FileSystemBridge.install(on: bridge, platform: platform)
        FileManagerBridge.install(on: bridge, platform: platform)
    }

    func file(_ relative: String, _ text: String = "secret") throws -> String {
        let url = base.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url.path
    }
    func text(_ path: String) -> String? { fm.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }

    /// Through the same dispatcher as the renderer's synchronous calls.
    func sync(_ member: String, _ args: [Any]) throws -> (value: Any?, error: String?) {
        let body = try JSONSerialization.data(withJSONObject: ["path": member, "args": args])
        let reply = try #require(JSONSerialization.jsonObject(with: bridge.handleSyncRequest(body)) as? [String: Any])
        return (reply["value"], reply["error"] as? String)
    }

    // MARK: Folders

    @Test func roots() throws {
        for root in platform.writableRoots {
            #expect(platform.isWritable(root + "/a"), "\(root)")
            #expect(platform.isReadable(root + "/a"), "\(root)")
        }
        let readOnly = platform.readableRoots.filter { !platform.writableRoots.contains($0) }
        #expect(readOnly.count == 3 + MediaLoader.legacyLocalRoots.count)
        for root in readOnly {
            #expect(platform.isReadable(root + "/a"), "\(root)")
            #expect(!platform.isWritable(root + "/a"), "\(root)")
        }
        for legacy in MediaLoader.legacyLocalRoots { #expect(readOnly.contains(legacy)) }
    }

    @Test func pathsOutside() throws {
        let data = platform.userData.path
        for path in ["", "a", "./a", "/etc/passwd", data + "-sibling/a", data + "/../x", base.path,
                     NSTemporaryDirectory() + "other-app/a", NSHomeDirectory() + "/.ssh/id_ed25519"] {
            #expect(!platform.isReadable(path), "\(path)")
            #expect(!platform.isWritable(path), "\(path)")
        }
    }

    @Test func linksLeadingOut() throws {
        let secret = try file("outside/secret.txt")
        let link = platform.userData.appendingPathComponent("link.txt").path
        let folder = platform.userData.appendingPathComponent("folder").path
        try fm.createSymbolicLink(atPath: link, withDestinationPath: secret)
        try fm.createSymbolicLink(atPath: folder, withDestinationPath: base.appendingPathComponent("outside").path)
        for path in [link, folder + "/secret.txt", folder + "/new.txt"] {
            #expect(!platform.isReadable(path), "\(path)")
            #expect(!platform.isWritable(path), "\(path)")
        }
        let inside = try file("data/inside.txt")
        let fine = platform.userData.appendingPathComponent("fine.txt").path
        try fm.createSymbolicLink(atPath: fine, withDestinationPath: inside)
        #expect(platform.isReadable(fine))
    }

    // MARK: Reads

    @Test func syncReadsOutsideLookAbsent() throws {
        let secret = try file("outside/secret.txt")
        for missing in [secret, secret + ".missing"] {
            #expect(try sync("$znode.fs.existsSync", [missing]).value as? Bool == false)
            #expect(try sync("$znode.fsExtra.existsSync", [missing]).value as? Bool == false)
            for member in ["$znode.fs.accessSync", "$znode.fs.statSync", "$znode.fsExtra.statSync", "$znode.fs.readdirSync"] {
                #expect(try sync(member, [missing]).error?.hasPrefix("ENOENT") == true, "\(member)")
            }
        }
        let folder = (secret as NSString).deletingLastPathComponent
        #expect(try sync("$znode.fs.readdirSync", [folder]).error?.hasPrefix("ENOENT") == true)
        for path in [folder, folder + "-missing"] {
            #expect(try sync("$znode.fsExtra.ensureDirSync", [path]).error?.hasPrefix("EACCES") == true)
        }
        #expect(EngineLog.shared.refusals.isSuperset(of: ["file exists", "file access", "file stat", "file readdir", "file mkdir"]))
    }

    @Test func insideStillWorks() throws {
        let inside = try file("data/a.txt", "hello")
        #expect(try sync("$znode.fs.existsSync", [inside]).value as? Bool == true)
        #expect((try sync("$znode.fs.statSync", [inside]).value as? [String: Any])?["size"] as? Int == 5)
        #expect((try sync("$znode.fs.readdirSync", [platform.userData.path]).value as? [String])?.contains("a.txt") == true)
        #expect(try sync("$znode.fsExtra.ensureDirSync", [platform.userData.path + "/x/y"]).error == nil)
        #expect(try sync("$znode.fs.unlinkSync", [inside]).error == nil)
        #expect(!fm.fileExists(atPath: inside))
    }

    /// Every asynchronous read, called from a real page.
    @Test func asyncReadsOutsideReturnNothing() async throws {
        let secret = try file("outside/secret.txt")
        let viewerKey = try file("outside/z_u.txt")
        let inside = try file("data/inside.txt", "hello")
        let harness = try HostHarness(files: ["index.html": "<html><body><script>window.seen={main:{}}</script></body></html>"]) { bridge in
            FileSystemBridge.install(on: bridge, platform: platform)
            FileManagerBridge.install(on: bridge, platform: platform)
        }
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["main"])
        func call(_ member: String, _ args: [String]) async -> String {
            let json = String(decoding: (try? JSONSerialization.data(withJSONObject: args)) ?? Data(), as: UTF8.self)
            return await harness.host.evaluate("""
                try { return JSON.stringify(await window.webkit.messageHandlers.zbridge.postMessage({kind:'call',path:'\(member)',args:\(json)})) }
                catch (e) { return 'ERR ' + (e.message || e) }
                """) as? String ?? "nil"
        }
        for member in ["$znode.fs.readFile", "$zFileManager.getFileArrayBuffer", "$zFileManager.readFileAsync", "$zFileManager.svcStatAsync"] {
            #expect(await call(member, [secret]).hasPrefix("ERR EACCES"), "\(member)")
            #expect(await !call(member, [inside]).hasPrefix("ERR"), "\(member)")
        }
        #expect(await call("$zFileManager.getViewerkey", [(viewerKey as NSString).deletingLastPathComponent]).hasPrefix("ERR EACCES"))
        for member in ["$znode.fs.stat", "$znode.fs.lstat", "$znode.fs.access", "$znode.fs.readdir", "$znode.fsPromise.stat",
                       "$znode.fsPromise.lstat", "$znode.fsPromise.access", "$znode.fsPromise.readdir"] {
            #expect(await call(member, [secret]).hasPrefix("ERR ENOENT"), "\(member)")
        }
        for member in ["$znode.fs.exists", "$znode.fsExtra.pathExists"] { #expect(await call(member, [secret]) == "false", "\(member)") }
        #expect(await call("$znode.fs.link", [secret, platform.userData.path + "/l"]).hasPrefix("ERR EACCES"))
        #expect(await call("$znode.nativelibs.fileUtilitiesAddon.detectHardlinksAsync", [secret, base.path]) == "[]")
        #expect(await call("$znode.fs.writeFile", [secret, "x"]).hasPrefix("ERR EACCES"))
        #expect(await call("$zFileManager.writeBufferToPath", [secret, "x"]).hasPrefix("ERR EACCES"))
        #expect(text(secret) == "secret")
        EngineLog.shared.flush()
        let log = try String(contentsOf: EngineLog.shared.url, encoding: .utf8)
        #expect(!log.contains(base.lastPathComponent))
    }

    @Test func errorsAreLoggedWithoutPaths() throws {
        #expect(EngineLog.describe(FileSystemBridge.FSError(code: "ENOENT", path: "/Users/me/x")) == "ENOENT")
        #expect(throws: (any Error).self) { try fm.removeItem(atPath: "/nonexistent/private-name") }
        do { try fm.removeItem(atPath: "/nonexistent/private-name") } catch { #expect(!EngineLog.describe(error).contains("private-name")) }
    }

    // MARK: Moves and copies

    @Test(arguments: ["$znode.fsExtra.renameSync", "$znode.fsExtra.copySync"])
    func refusedOrMissingSourceKeepsTheDestination(_ member: String) throws {
        let secret = try file("outside/secret.txt")
        for source in [secret, platform.userData.path + "/missing.txt"] {
            let target = try file("data/target.txt", "keep me")
            #expect(try sync(member, [source, target]).error != nil)
            #expect(text(target) == "keep me")
        }
        #expect(text(secret) == "secret")
        let outside = try file("outside/target.txt", "keep me")
        #expect(try sync(member, [try file("data/s.txt"), outside]).error?.hasPrefix("EACCES") == true)
        #expect(text(outside) == "keep me")
    }

    @Test(arguments: ["$znode.fsExtra.renameSync", "$znode.fsExtra.copySync"])
    func ontoItselfKeepsTheFile(_ member: String) throws {
        let path = try file("data/same.txt", "keep me")
        #expect(try sync(member, [path, path]).error == nil)
        #expect(text(path) == "keep me")
        let child = try file("data/parent/child.txt", "keep me")
        #expect(try sync(member, [child, (child as NSString).deletingLastPathComponent]).error?.hasPrefix("EINVAL") == true)
        #expect(text(child) == "keep me")
    }

    @Test func moveNeedsAWritableSourceAndCopyOnlyAReadableOne() throws {
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Olaz/olaz-test-\(UUID()).txt")
        try fm.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: cache)
        defer { try? fm.removeItem(at: cache) }
        let target = platform.userData.path + "/t.txt"
        #expect(try sync("$znode.fsExtra.renameSync", [cache.path, target]).error?.hasPrefix("EACCES") == true)
        #expect(text(cache.path) == "cached")
        #expect(try sync("$znode.fsExtra.copySync", [cache.path, target]).error == nil)
        #expect(text(target) == "cached")
        #expect(EngineLog.shared.refusals.contains("file move"))
    }

    @Test func allowedMoveReplacesTheDestination() throws {
        let source = try file("data/a.txt", "new"), target = try file("data/b.txt", "old")
        #expect(try sync("$znode.fsExtra.renameSync", [source, target]).error == nil)
        #expect(text(target) == "new")
        #expect(!fm.fileExists(atPath: source))
    }

    /// A hard link shares its file, so linking out of a read-only folder would make that file writable.
    @Test func linkNeedsAWritableSource() async throws {
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Olaz/olaz-test-\(UUID()).txt")
        try fm.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: cache)
        defer { try? fm.removeItem(at: cache) }
        let inside = try file("data/inside.txt")
        let harness = try HostHarness(files: ["index.html": "<script>window.seen={main:{}}</script>"]) { FileSystemBridge.install(on: $0, platform: platform) }
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["main"])
        func link(_ from: String, _ to: String) async -> String {
            await harness.host.evaluate("try{await webkit.messageHandlers.zbridge.postMessage({kind:'call',path:'$znode.fs.link',args:['\(from)','\(to)']});return 'ok'}catch(e){return String(e.message||e)}") as? String ?? "nil"
        }
        #expect(await link(cache.path, platform.userData.path + "/l1").hasPrefix("EACCES"))
        #expect(!fm.fileExists(atPath: platform.userData.path + "/l1"))
        #expect(await link(inside, platform.userData.path + "/l2") == "ok")
    }

    /// `..` after a link is resolved by the kernel from the link's target, not from where the path seems to be.
    @Test func dotDotIsRefused() throws {
        let outside = base.appendingPathComponent("outside/sub", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createDirectory(at: platform.userData, withIntermediateDirectories: true)
        let data = platform.userData.path
        try fm.createSymbolicLink(atPath: data + "/folder", withDestinationPath: outside.path)
        let source = try file("data/s.txt")
        for target in [data + "/folder/../new.txt", data + "/folder/../deep/new.txt", data + "/x/../new.txt", data + "/.."] {
            #expect(try sync("$znode.fsExtra.copySync", [source, target]).error?.hasPrefix("EACCES") == true, "\(target)")
            #expect(!platform.isReadable(target) && !platform.isWritable(target), "\(target)")
        }
        #expect(try sync("$znode.fsExtra.ensureDirSync", [data + "/folder/../made/a"]).error?.hasPrefix("EACCES") == true)
        #expect(try fm.contentsOfDirectory(atPath: base.appendingPathComponent("outside").path) == ["sub"])
        #expect(platform.isReadable(data + "/..hidden") && platform.isReadable(data + "/a..b"))
    }

    @Test func folderOntoItsOwnDescendantKeepsBoth() throws {
        let leaf = try file("data/tree/sub/leaf.txt", "keep me")
        let tree = platform.userData.path + "/tree"
        for member in ["$znode.fsExtra.renameSync", "$znode.fsExtra.copySync"] {
            #expect(try sync(member, [tree, tree + "/sub"]).error?.hasPrefix("EINVAL") == true)
            #expect(text(leaf) == "keep me")
        }
    }

    @Test func databasesOutsideAreNotReachableThroughSQL() async throws {
        let host = SQLiteHost(root: platform.userData.appendingPathComponent("sqlite"))
        let other = SQLiteHost(root: base.appendingPathComponent("outside"))
        _ = try await other.open("victim", requestedVersion: nil, sessional: false)
        _ = try await other.run("victim", .init(query: "CREATE TABLE t (x)", params: []))
        await other.closeAll()
        let victim = base.appendingPathComponent("outside/victim.db").path, planted = base.appendingPathComponent("outside/planted.db").path
        _ = try await host.open("mine", requestedVersion: nil, sessional: false)
        _ = try await host.run("mine", .init(query: "CREATE TABLE t (x)", params: []))
        for (query, params) in [("ATTACH DATABASE '\(victim)' AS v", []), ("ATTACH DATABASE ? AS w", [victim]), ("ATTACH ('\(victim)' || '') AS x", []),
                                ("VACUUM INTO '\(planted)'", []), ("VACUUM INTO ?", [planted])] as [(String, [Any])] {
            await #expect(throws: SQLiteHost.SQLiteError.self, "\(query)") { try await host.run("mine", .init(query: query, params: params)) }
        }
        #expect(!fm.fileExists(atPath: planted))
        _ = try await host.run("mine", .init(query: "VACUUM", params: []))      // ordinary maintenance still works
        _ = try await host.run("mine", .init(query: "INSERT INTO t VALUES (1)", params: []))
        #expect(try await host.all("mine", .init(query: "SELECT x FROM t", params: [])).count == 1)
        await host.closeAll()
    }

    // MARK: Opening

    func open(_ path: String, _ operation: String = "openPath") -> (result: Bool, opened: [String], revealed: [String]) {
        var opened: [String] = [], revealed: [String] = []
        let workspace = ShellOpenPolicy.Workspace(open: { opened.append($0.path); return true }, reveal: { revealed.append($0.path) })
        let result = ShellOpenPolicy.perform(operation, path: path, platform: platform, workspace: workspace)
        return (result, opened, revealed)
    }

    @Test func documentsAndFoldersOpen() throws {
        for path in [try file("data/a.pdf"), try file("data/b.txt"), try file("data/photo.jpg"), platform.userData.path] {
            #expect(open(path) == (true, [path], []), "\(path)")
        }
    }

    @Test func codeIsRevealedInstead() throws {
        for name in ["a.command", "a.COMMAND", "a.terminal", "a.pkg", "a.sh", "a.py", "a.webloc", "a.url", "a.mobileconfig", "a.configprofile", "a.prefPane", "a.saver", "a.jnlp", "a.shortcut", "a.webarchive", "a.inetloc", "a.fileloc", "a.jar", "a.applescript"] {
            let path = try file("data/" + name)
            #expect(open(path) == (false, [], [path]), "\(name)")
        }
        let script = try file("data/noextension", "#!/bin/sh\n")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        #expect(open(script) == (false, [], [script]))
        let executableText = try file("data/notes.txt")     // a harmless type, so only the execute bit can refuse it
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableText)
        #expect(open(executableText) == (false, [], [executableText]))
        _ = try file("data/Fake.app/Contents/Info.plist", "<plist/>")
        let app = platform.userData.path + "/Fake.app"
        #expect(open(app) == (false, [], [app]))
        let code = try file("data/real.command")
        let disguised = platform.userData.path + "/photo.jpg"
        try fm.createSymbolicLink(atPath: disguised, withDestinationPath: code)
        #expect(open(disguised).opened.isEmpty)
        #expect(EngineLog.shared.refusals.contains("open may run code"))
    }

    @Test func finderAliasIsNotFollowed() throws {
        let target = URL(fileURLWithPath: try file("outside/target.txt"))
        let alias = platform.userData.appendingPathComponent("invoice.pdf")
        let bookmark = try target.bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: alias)
        #expect(open(alias.path).opened.isEmpty)
    }

    @Test func outsideIsNeitherOpenedNorRevealed() throws {
        for path in [try file("outside/a.pdf"), "/Applications", "", "a.pdf", platform.userData.path + "/missing.pdf"] {
            #expect(open(path) == (false, [], []), "\(path)")
            #expect(open(path, "showItemInFolder") == (false, [], []), "\(path)")
        }
        let inside = try file("data/a.pdf")
        #expect(open(inside, "showItemInFolder") == (true, [], [inside]))
        #expect(EngineLog.shared.refusals.contains("open outside the readable folders"))
    }

    @Test func blockedTypesComeFromEitherName() {
        let cached = URL(fileURLWithPath: "/tmp/0a1b2c")
        #expect(ShellOpenPolicy.mayExecute(cached, displayName: "invoice.command"))
        #expect(ShellOpenPolicy.mayExecute(URL(fileURLWithPath: "/tmp/x.pkg"), displayName: "invoice.pdf"))
        #expect(!ShellOpenPolicy.mayExecute(cached, displayName: "invoice.pdf"))
    }
}
