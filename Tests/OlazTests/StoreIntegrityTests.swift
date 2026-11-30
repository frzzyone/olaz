import Foundation
import Testing
import WebKit
@testable import Olaz

/// The electron-store files (`<userData>/<name>.json`): settings, the storage backend choice, sealed secrets.
@MainActor
@Suite(.serialized)
struct StoreIntegrityTests {
    private func platform() -> ZaloPlatform {
        ZaloPlatform(appVersion: "0", userData: FileManager.default.temporaryDirectory.appendingPathComponent("OlazStores-\(UUID().uuidString)", isDirectory: true))
    }

    @Test func aCorruptStoreIsNotReplacedByAPartialUpdate() throws {
        let platform = platform()
        let safe = SafeStorage(platform: platform)
        _ = try safe.execute("set", ["device-key", "secret"])
        #expect(try safe.execute("get", ["device-key"]) as? String == "secret")
        // Torn by a crash of another writer, a disk error, a hand edit: the secrets may still be recoverable from it.
        let torn = Data(#"{"zsskd": {"device-key": "c2VhbGVk"#.utf8)
        try torn.write(to: platform.storeURL("zsafe-storage"))
        #expect(throws: (any Error).self) { _ = try safe.execute("set", ["other", "value"]) }
        #expect(try Data(contentsOf: platform.storeURL("zsafe-storage")) == torn)
        #expect(throws: (any Error).self) { try platform.updateStore("zsafe-storage") { $0["x"] = 1 } }
        #expect(try Data(contentsOf: platform.storeURL("zsafe-storage")) == torn)
        // A store that does not exist yet, or is empty, is simply new.
        #expect(try platform.updateStore("fresh") { $0["x"] = 1 }["x"] as? Int == 1)
        try Data().write(to: platform.storeURL("empty"))
        #expect(try platform.updateStore("empty") { $0["x"] = 1 }["x"] as? Int == 1)
    }

    @Test func updatesFollowDotPaths() throws {
        let platform = platform()
        func update(_ ops: [[Any]]) throws -> [String: Any] {
            try platform.updateStore("config") { store in ops.forEach { ZaloPlatform.apply($0, to: &store) } }
        }
        _ = try update([["set", "a.b.c", 1], ["set", "a.d", "x"], ["set", "top", ["k": true]]])
        var store = try update([["delete", "a.b.c"], ["set", "a.d.e", 2], ["delete", "missing.key"]])
        #expect(store["a"] as? NSDictionary == ["b": [String: Any](), "d": ["e": 2]] as NSDictionary)
        #expect(store["top"] as? NSDictionary == ["k": true] as NSDictionary)
        store = try update([["replace", ["only": 1]]])
        #expect(store as NSDictionary == ["only": 1] as NSDictionary)
        #expect(try update([["clear"]]).isEmpty)
        #expect(platform.readStore("config").isEmpty)
        // Not JSON (bytes a page passed): refused, not an Objective-C exception.
        #expect(throws: (any Error).self) { try update([["set", "bytes", Data([1, 2])]]) }
    }

    @Test func theSQLiteBackendIsKeptWhenItsChoiceWasLost() throws {
        let platform = platform()
        // First launch: SQLite is chosen, but the choice could not be saved (full disk); the session then creates
        // databases, and the official client its own `database-config`.
        try FileManager.default.createDirectory(at: platform.storeURL("olaz-storage"), withIntermediateDirectories: true)
        #expect(ZaloMainProcess.chooseStorage(platform: platform, environment: [:]) == .sqlite)
        let databases = platform.userData.appendingPathComponent("sqlite/_production/user", isDirectory: true)
        try FileManager.default.createDirectory(at: databases, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: databases.appendingPathComponent("messages.db"))
        try platform.writeStore("database-config", ["x": 1])
        try FileManager.default.removeItem(at: platform.storeURL("olaz-storage"))
        #expect(ZaloMainProcess.chooseStorage(platform: platform, environment: [:]) == .sqlite)
        #expect(platform.readStore("olaz-storage")["backend"] as? String == "sqlite")
    }

    @Test func anInstallThatOnlyHoldsIndexedDBDataStaysOnIt() throws {
        let platform = platform()
        try platform.writeStore("database-config", ["x": 1])
        #expect(ZaloMainProcess.chooseStorage(platform: platform, environment: [:]) == .indexedDB)
        #expect(ZaloMainProcess.chooseStorage(platform: self.platform(), environment: [:]) == .sqlite)
    }

    /// Two documents of the renderer (here a page and its frame; in the app the main window and the shared-worker
    /// window) each hold their own copy of a store.
    @Test func pagesDoNotOverwriteEachOthersKeys() async throws {
        let platform = platform()
        let mainProcess = ZaloMainProcess(platform: platform)
        let page = """
        <html><body><script>
        window.store = () => window.__zaloLocal['$zelectron.getElectronStore']({ name: 'shared', defaults: { fromDefaults: 1 } });
        window.seen = { main: {} };
        </script><iframe srcdoc="<script>parent.frameStore = () => window.__zaloLocal['$zelectron.getElectronStore']({ name: 'shared' });</script>"></iframe></body></html>
        """
        let harness = try HostHarness(files: ["index.html": page]) { BridgeImplementation.install(on: $0, platform: platform, mainProcess: mainProcess) }
        _ = try await harness.load(expecting: ["main"])
        let result = await harness.host.evaluate("""
        const deadline = Date.now() + 5000;
        while (!window.frameStore && Date.now() < deadline) await new Promise((r) => setTimeout(r, 20));
        const main = window.store(), frame = window.frameStore();   // both copies are read now
        main.set('a.one', 1);
        frame.set('b', 2);
        main.set({ c: 3, 'a.two': 2 });
        frame.delete('a.one');
        main.set('d', undefined);
        return { main: main.store, frame: frame.store };
        """) as? [String: Any]
        let file = platform.readStore("shared") as NSDictionary
        #expect(file == ["a": ["two": 2], "b": 2, "c": 3] as NSDictionary)
        // Each page sees the file as of its own last change, over its defaults.
        #expect(result?["main"] as? NSDictionary == ["fromDefaults": 1, "a": ["two": 2], "b": 2, "c": 3] as NSDictionary)
        #expect(result?["frame"] as? NSDictionary == ["a": ["two": 2], "b": 2, "c": 3] as NSDictionary)

        // A file that cannot be read: the page's write fails, and the file stays as it is.
        let torn = Data(#"{"a": {"#.utf8)
        try torn.write(to: platform.storeURL("shared"))
        let outcome = await harness.host.evaluate("try { window.store().set('e', 5); return 'written'; } catch (e) { return 'threw'; }") as? String
        #expect(outcome == "threw")
        #expect(try Data(contentsOf: platform.storeURL("shared")) == torn)
        harness.host.shutdown()
    }
}
