import AppKit
import Foundation
import Testing
@testable import Olaz

@MainActor
@Suite(.serialized)
struct PhoneSyncTests {
    private func state(_ phase: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["transfer": ["phase": phase].merging(extra) { _, new in new }]
    }

    @Test func hiddenSyncLeavesTheWindowUsable() {
        let engine = ZaloEngine()
        #expect(!engine.isTransferModal)
        engine.handleTransfer(state: state("transferring", ["stage": "otherMessages", "progress": 0.4]))
        #expect(engine.isTransferModal)
        engine.dismissTransfer()                                    // at once, before the adapter answers
        #expect(engine.transfer?.minimized == true && engine.transfer?.progress == 0.4)
        #expect(!engine.isTransferModal && engine.isSyncing)
        engine.handleTransfer(state: state("transferring", ["minimized": true, "progress": 0.6]))
        #expect(!engine.isTransferModal && engine.transfer?.progress == 0.6)
        engine.showTransfer()
        #expect(engine.isTransferModal)
        engine.handleTransfer(state: state("failed", ["errorName": "EXCEEDED_MAX_BATCH_FAIL", "errorCode": 1116]))
        #expect(engine.isTransferModal && !engine.isSyncing)
        engine.dismissTransfer()
        #expect(engine.transfer == nil)
    }

    @Test func failuresAreDescribed() {
        for name in ["EXCEEDED_MAX_BATCH_FAIL", "PC_GET_NOISED_ID_FAILED"] {
            let text = ZaloEngine.transferErrorText(code: 1116, name: name)
            #expect(!text.contains("1116") && text.contains("hội thoại"), "\(name)")
        }
        #expect(MessageTransferState(phase: .transferring, syncedConversations: 0, stage: "waitForNetwork").stageTitle.contains("mạng"))
    }

    @Test func theMacStaysAwakeOnlyWhileSyncing() {
        let engine = ZaloEngine()
        for (phase, awake) in [("offer", false), ("waitingForPhone", true), ("transferring", true), ("finished", false), ("transferring", true), ("failed", false)] {
            engine.handleTransfer(state: state(phase))
            #expect(TransferGuard.isHoldingAwake == awake, "\(phase)")
        }
        engine.handleTransfer(state: state("transferring", ["minimized": true]))
        #expect(TransferGuard.isHoldingAwake)
        engine.handleTransfer(state: ["transfer": NSNull()])
        #expect(!TransferGuard.isHoldingAwake)
        engine.handleTransfer(state: state("transferring"))
        engine.forgetAccount()
        #expect(!TransferGuard.isHoldingAwake)
    }

    @Test func quittingAsksOnlyWhileSyncing() {
        let engine = ZaloEngine()
        var asked = 0
        func quit(_ answer: Bool) -> NSApplication.TerminateReply { TransferGuard.terminateReply { asked += 1; return answer } }
        #expect(quit(false) == .terminateNow && asked == 0)
        engine.handleTransfer(state: state("transferring", ["minimized": true]))
        #expect(quit(false) == .terminateCancel && asked == 1)
        #expect(quit(true) == .terminateNow && asked == 2)
        engine.handleTransfer(state: ["transfer": NSNull()])
        #expect(quit(false) == .terminateNow && asked == 2)
    }

    /// The page went away (crash, reload): its sync cannot be shown or controlled, and must not hold the Mac awake.
    @Test func theEndOfThePageEndsWhatItShowed() async throws {
        let harness = try HostHarness(files: ["index.html": "<script>window.seen={main:{}}</script>"])
        defer { harness.host.shutdown() }
        let engine = ZaloEngine()
        engine.adopt(host: harness.host, mainProcess: ZaloMainProcess(platform: ZaloPlatform(appVersion: "0", userData: FileManager.default.temporaryDirectory.appendingPathComponent("olaz-sync-\(UUID())"))))
        _ = try await harness.load(expecting: ["main"])
        engine.handleTransfer(state: state("transferring"))
        #expect(engine.isTransferModal && TransferGuard.isHoldingAwake)
        harness.host.webViewWebContentProcessDidTerminate(harness.host.webView)
        #expect(engine.transfer == nil && !TransferGuard.isHoldingAwake)
    }

    // MARK: Store

    /// Two pages, as in the app: one deletes a database the other has open.
    @Test func databaseDeletedByAnotherPageIsReopenedWithItsSchema() async throws {
        let sql = SQLiteHost(root: FileManager.default.temporaryDirectory.appendingPathComponent("olaz-phonesync-\(UUID())"))
        func page() throws -> HostHarness {
            try HostHarness(files: ["index.html": "<script>window.seen={main:{}}</script>"]) { sql.install(on: $0); $0.value("$znode.sqliteHostEnabled", true) }
        }
        let a = try page(), b = try page()
        defer { a.host.shutdown(); b.host.shutdown() }
        // The official client's end of the channel: sends statements, and runs the schema migration when asked.
        let client = """
            window.migrations = 0; window.port = null;
            window.__zaloBridge.ipcHasListener = () => true;
            window.__zaloBridge.ipcEmitPorts = (c, args, ports) => { window.port = ports[0]; window.port.onmessage = onMessage; };
            window.__zaloBridge.ipcEmit = () => {};
            const waiting = new Map(); let seq = 0;
            const onMessage = async (e) => { const m = e.data, id = m['zmsg-port-msg-id'];
              if (m.type === 'invoke-msg-response') { const w = waiting.get(id); waiting.delete(id); m.error ? w.reject(m.error) : w.resolve(m.result); return; }
              window.migrations++;
              await send('CREATE TABLE IF NOT EXISTS t (x)', true); await send('PRAGMA user_version=3', true);
              window.port.postMessage({ 'zmsg-port-msg-id': id, type: 'invoke-msg-response', error: null, result: null }); };
            const send = (query, migrate) => new Promise((resolve, reject) => { const id = 'c' + (++seq); waiting.set(id, { resolve, reject });
              window.port.postMessage({ 'zmsg-port-msg-id': id, type: 'invoke-msg-request', data: { typeID: 'SQL_STATEMENT', data: {
                connection: { fullname: 'm', version: 3, sessional: false }, libMethod: 'run', statement: { query: { query, params: 0 }, params: [], migrate } } } }); });
            window.send = send;
            await window.__zaloLocal['$zMsgChannel.requestOpenChannelTo']('render', 'utility-process-sqlite', 'dal');
            while (!window.port) await new Promise(r => setTimeout(r, 10));
            return true;
            """
        for harness in [a, b] {
            _ = try await harness.load(expecting: ["main"])
            #expect(await harness.host.evaluate(client) as? Bool == true)
        }
        let insert = "try { await window.send('INSERT INTO t VALUES (1)'); return 'ok' } catch (e) { return e.message || String(e) }"
        #expect(await a.host.evaluate(insert) as? String == "ok")
        #expect(await b.host.evaluate(insert) as? String == "ok")
        #expect(await a.host.evaluate("return window.migrations") as? Int == 1)
        await sql.delete("m")                                                  // as another page's DELETE_DB does
        #expect(await b.host.evaluate(insert) as? String == "ok")
        #expect(await b.host.evaluate("return window.migrations") as? Int == 1)
        #expect(await a.host.evaluate(insert) as? String == "ok")
        #expect(try await sql.all("m", .init(query: "SELECT x FROM t", params: [])).count == 2)
        // A real error is still an error, and is not retried.
        #expect((await a.host.evaluate("try { await window.send('INSERT INTO nope VALUES (1)'); return 'ok' } catch (e) { return e.code }") as? String) == "SQLITE_ERROR")
        await sql.closeAll()
    }
}
