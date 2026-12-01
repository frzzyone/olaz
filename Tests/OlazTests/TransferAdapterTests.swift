import Foundation
import JavaScriptCore
import Testing
@testable import Olaz

/// Runs the real `transfer-adapter.js` against fake official services and a fake clock.
@MainActor
@Suite struct TransferAdapterTests {
    @MainActor final class Harness {
        let context = JSContext()!
        private static let fakes = """
            var window = this, posts = [], diags = [], calls = [], scans = 0, now = 0, seq = 0, timers = {}, ready = true;
            window.webkit = { messageHandlers: { zstate: { postMessage: function (m) { posts.push(JSON.parse(JSON.stringify(m))); } },
                                                 zlog: { postMessage: function (s) { diags.push(s); } } } };
            var location = { pathname: '/index.html' };
            function setTimeout(f, ms) { timers[++seq] = { f: f, at: now + (ms || 0) }; return seq; }
            function setInterval(f, ms) { timers[++seq] = { f: f, at: now + ms, every: ms }; return seq; }
            function clearTimeout(id) { delete timers[id]; } var clearInterval = clearTimeout;
            Date.now = function () { return now; };
            function tick(ms) { var end = now + ms; for (;;) { var id = null; for (var k in timers) if (timers[k].at <= end && (id === null || timers[k].at < timers[id].at)) id = k;
              if (id === null) break; var t = timers[id]; now = t.at; if (t.every) t.at += t.every; else delete timers[id]; t.f(); } now = end; }
            function both(o) { var r = {}; for (var k in o) { r[k] = o[k]; r[o[k]] = k; } return r; }
            var SC = { SyncGuideOpenMobile: 1, SyncGuideConfirmMobile: 2, SyncingConversationList: 3, SyncingPreviewAndRecentMessages: 4,
                       SyncingOtherMessages: 5, SyncSuccess: 6, Error: 7, WaitForNetwork: 8, SuggestNewSync: 9 };
            var modules = [both(SC), both({ FIRST_TIME_LOGIN: 3, MANUAL: 1, AUTO_SYNC: 2, SETTING: 6, RETRY_ON_FAILED_POPUP: 9, AUTO_REQUEST_SYNC: 12 }),
              both({ OK: 0, INVALID_STATE: 1, WORKER_NOT_READY: 2 }), both({ NO_ERROR: 0, PC_LOW_STORAGE: 5, USER_DONT_CONFIRM: 7, NO_NETWORK: 1106, EXCEEDED_MAX_BATCH_FAIL: 1116 }),
              { ON_START: 'a', ON_FAILED: 'b', ON_SUCCESS: 'c', ON_SYNCING: 'd' }, { USER_CANCELLED: 'USER_CANCELLED', PC_USER_LOGOUT: 'x' }];
            var listeners = {}, onSync = null;
            var m2 = { running: false, src: 3, addEventListener: function (e, f) { listeners[e] = f; }, isSyncRunning: function () { return m2.running; },
              canSync: function () { return m2.running ? 1 : 0; }, isFeatureEnabledBySyncSource: function () { return true; },
              sync: function (s) { calls.push('sync:' + s); m2.src = s; return onSync ? onSync() : undefined; },
              cancelSyncIfRunning: function (r) { calls.push('cancel'); m2.running = false; ui.state = { screen: 0 }; fire('b', { errorCode: 1006 }); },
              machine: { getCurrentSyncMachineInfo: function () { return { syncSource: m2.src }; } } };
            var ui = { name: 'sync-ui-service', showSyncGuideOpenMobile: function () {}, state: { screen: 0 },
              setState: function (p) { ui.state = Object.assign({}, ui.state, p); }, hidePopup: function () { calls.push('hidePopup'); },
              clearErrorAndHideAllUI: function () { ui.state = { screen: 0 }; } };
            var ctl = { needTransferMessages: function () {}, callTransferMessages: function () { calls.push('call'); return onSync ? onSync() : undefined; },
              UIManager: { UIState: { transfer_modal: { isDisplayed: false } }, setUIState: function () {}, dataState: {} }, isSyncV2Enabled: function () { return true; },
              syncMessagesV2Module: m2, hideTransferMessagesModal: function () { ctl.UIManager.UIState.transfer_modal.isDisplayed = false; }, shouldTransferMessages: function () { return false; } };
            window.__zaloRequire = {};
            window.__zaloDI = function () { scans++; return ready ? [{ instance: ctl }, { instance: ui }, { instance: m2 }] : []; };
            window.__zaloEachExport = function (r, f) { modules.forEach(f); };
            function fire(e, o) { if (listeners[e]) listeners[e](o || {}); }
            function begin(screen) { m2.running = true; fire('a'); ui.setState({ screen: SC[screen] }); tick(100); }
            function fail(code) { m2.running = false; ui.setState({ screen: SC.Error, error: code }); fire('b', { errorCode: code }); }
            function last() { var p = posts.filter(function (p) { return 'transfer' in p; }).pop(); return p ? p.transfer : null; }
            function shown() { var t = last(); return t ? t.phase + (t.stage ? '/' + t.stage : '') + (t.errorName ? ':' + t.errorName : '') + (t.minimized ? ' hidden' : '') : 'nothing'; }
            function manual() { tick(600); return window.__zaloTransfer.start(); }
            """

        init(_ before: String = "") {
            context.exceptionHandler = { _, error in Issue.record("JS: \(String(describing: error))") }
            context.evaluateScript(Self.fakes)
            context.evaluateScript(before)
            context.evaluateScript(OfficialClientHost.hostScript("transfer-adapter"))
        }

        func run(_ script: String) { context.evaluateScript(script) }
        func text(_ expression: String) -> String { context.evaluateScript(expression)?.toString() ?? "nil" }
        var shown: String { text("shown()") }
        var calls: String { text("calls.join()") }
    }

    @Test func normalRun() {
        let h = Harness()
        #expect(h.text("manual()") == "started")
        h.run("begin('SyncGuideOpenMobile')"); #expect(h.shown == "waitingForPhone/openMobile")
        h.run("ui.setState({screen: SC.SyncingOtherMessages, progressSyncOtherMessages: 40}); tick(100)")
        #expect(h.shown == "transferring/otherMessages")
        h.run("m2.running = false; ui.setState({screen: SC.SyncSuccess}); fire('c'); tick(100)")
        #expect(h.shown == "finished")
        h.run("ui.state = {screen: 0}; tick(30000)"); #expect(h.shown == "nothing")
        #expect(h.calls == "sync:6")
    }

    // MARK: Hidden

    @Test func hiddenSyncKeepsItsStateAndControls() {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); window.__zaloTransfer.dismiss('transferring'); tick(100)")
        #expect(h.shown == "transferring/otherMessages hidden")
        h.run("ui.setState({progressSyncOtherMessages: 70}); tick(100)")
        #expect(h.text("last().stageProgress") == "0.7")
        h.run("window.__zaloTransfer.show(); tick(100)"); #expect(h.shown == "transferring/otherMessages")
        h.run("window.__zaloTransfer.dismiss('transferring'); tick(100); window.__zaloTransfer.respond(false, 'transferring'); tick(100)")
        #expect(h.calls.hasSuffix("cancel"))
        #expect(h.shown == "nothing")
    }

    @Test(arguments: [("fail(1116)", "failed:EXCEEDED_MAX_BATCH_FAIL"), ("m2.running = false; ui.setState({screen: SC.SyncSuccess}); fire('c')", "finished")])
    func resultOfAHiddenSyncIsShown(_ end: String, _ expected: String) {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); window.__zaloTransfer.dismiss('transferring'); tick(100); \(end); tick(100)")
        #expect(h.shown == expected)
    }

    @Test func theNextSyncIsNotHidden() {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); window.__zaloTransfer.dismiss('transferring'); tick(100); window.__zaloTransfer.respond(false, 'transferring'); tick(2000)")
        h.run("manual(); begin('SyncGuideOpenMobile')")
        #expect(h.shown == "waitingForPhone/openMobile")
    }

    // MARK: Network

    @Test func networkDropIsWaitingWhileTheSyncRuns() {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); ui.setState({progressSyncOtherMessages: 40}); tick(100); ui.setState({screen: SC.WaitForNetwork}); tick(100)")
        #expect(h.shown == "transferring/waitForNetwork")
        h.run("window.__zaloTransfer.respond(true, 'transferring'); tick(100)")
        #expect(h.calls == "sync:6")
        h.run("ui.setState({screen: SC.SyncingOtherMessages}); tick(100)"); #expect(h.shown == "transferring/otherMessages")
        h.run("ui.setState({screen: SC.WaitForNetwork}); tick(100); window.__zaloTransfer.respond(false, 'transferring'); tick(100)")
        #expect(h.calls == "sync:6,cancel")
    }

    @Test func networkDropThatEndedTheSyncIsAFailure() {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); m2.running = false; ui.setState({screen: SC.WaitForNetwork}); tick(100)")
        #expect(h.shown == "failed:NO_NETWORK")
        h.run("window.__zaloTransfer.respond(true, 'failed'); tick(100)")
        #expect(h.calls == "sync:6,sync:9")
    }

    /// A failure card the user still sees while the official client has already gone on.
    @Test func retryDoesNotStartASecondSync() {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); fail(1106); tick(100); m2.running = true; ui.setState({screen: SC.SyncingOtherMessages}); window.__zaloTransfer.respond(true, 'failed'); tick(100)")
        #expect(h.calls == "sync:6")
        #expect(h.shown.hasPrefix("transferring"))
    }

    // MARK: Every start has an outcome

    @Test func retryThatFailsAtOnceIsShown() {
        let h = Harness()
        h.run("manual(); begin('SyncGuideOpenMobile'); fail(1106); tick(100); onSync = function () { fire('a'); fail(1106); }; window.__zaloTransfer.respond(true, 'failed'); tick(5000)")
        #expect(h.shown == "failed:NO_NETWORK")
        #expect(h.calls == "sync:6,sync:9")
    }

    @Test func acceptedOfferThatFailsAtOnceIsShown() {
        let h = Harness("ctl.UIManager.UIState.transfer_modal.isDisplayed = true;")
        h.run("tick(700)"); #expect(h.shown == "offer/modal")
        h.run("onSync = function () { fire('a'); fail(1106); }; window.__zaloTransfer.respond(true, 'offer'); tick(5000)")
        #expect(h.shown == "failed:NO_NETWORK")
    }

    @Test(arguments: ["throw new Error('secret text')", "return Promise.reject(new Error('secret text'))"])
    func rejectedStartIsShownAndItsTextIsNotLogged(_ body: String) {
        let h = Harness()
        h.run("tick(600); onSync = function () { \(body) }; window.__zaloTransfer.start()")
        h.run("tick(1000)")
        #expect(h.shown == "failed")
        #expect(!h.text("diags.join()").contains("secret"))
    }

    @Test func startThatDoesNothingIsShown() {
        let h = Harness()
        h.run("manual(); tick(14000)"); #expect(h.shown == "nothing")
        h.run("tick(2000)"); #expect(h.shown == "failed")
        h.run("begin('SyncingOtherMessages')"); #expect(h.shown == "transferring/otherMessages")
    }

    @Test func runningButSilentStartIsNotAFailure() {
        let h = Harness()
        h.run("manual(); m2.running = true; tick(20000)")
        #expect(h.shown.hasPrefix("transferring"))
    }

    @Test func cancelIsNotAFailure() {
        let h = Harness()
        h.run("var reject; tick(600); onSync = function () { return new Promise(function (a, b) { reject = b; }); }; window.__zaloTransfer.start(); begin('SyncGuideOpenMobile')")
        h.run("window.__zaloTransfer.respond(false, 'waitingForPhone'); tick(100); reject(new Error('cancelled'))")
        h.run("tick(60000)")
        #expect(h.shown == "nothing")
    }

    @Test func lateRejectionDoesNotReplaceTheResult() {
        let h = Harness()
        h.run("var reject; tick(600); onSync = function () { return new Promise(function (a, b) { reject = b; }); }; window.__zaloTransfer.start(); begin('SyncingOtherMessages')")
        h.run("fail(1116); tick(100); reject(new Error('x'))"); h.run("tick(100)")
        #expect(h.shown == "failed:EXCEEDED_MAX_BATCH_FAIL")
    }

    @Test func rejectionOfAnEarlierStartDoesNotTouchALaterOne() {
        let h = Harness()
        // The later start has shown nothing yet, so only its identity protects it.
        h.run("var reject; tick(600); onSync = function () { return new Promise(function (a, b) { reject = b; }); }; window.__zaloTransfer.start(); begin('SyncGuideOpenMobile'); fail(1106); tick(100); onSync = null; ui.state = {screen: 0}; window.__zaloTransfer.respond(true, 'failed'); tick(100); reject(new Error('x'))")
        h.run("tick(100)")
        #expect(h.shown == "nothing")
        h.run("begin('SyncingOtherMessages')")
        #expect(h.shown == "transferring/otherMessages")
    }

    @Test func rejectionWhileTheSyncRunsIsNotAFailure() {
        let h = Harness()
        h.run("var reject; tick(600); onSync = function () { return new Promise(function (a, b) { reject = b; }); }; window.__zaloTransfer.start(); begin('SyncingOtherMessages'); reject(new Error('x'))")
        h.run("tick(100)")
        #expect(h.shown == "transferring/otherMessages")
    }

    /// The official client takes a moment before it runs, and shows no progress screen at all.
    @Test func slowStartWithoutScreensIsFollowedToItsEnd() {
        let h = Harness()
        h.run("manual(); tick(2000); m2.running = true; tick(2000)")     // seen by the periodic check
        #expect(h.shown.hasPrefix("transferring"))
        h.run("tick(60000)"); #expect(h.shown.hasPrefix("transferring"))
        h.run("m2.running = false; ui.state = {screen: 0}; fire('b', {errorCode: 1116}); tick(100)")
        #expect(h.shown == "failed:EXCEEDED_MAX_BATCH_FAIL")
    }

    @Test(arguments: [50, 1000, 14000])
    func startThatFailsAMomentLaterKeepsItsReason(_ delay: Int) {
        let h = Harness()
        h.run("manual(); tick(\(delay)); fire('a'); fail(1106); tick(100)")
        #expect(h.shown == "failed:NO_NETWORK")
    }

    /// After a result the user saw, a sync the official client runs by itself is none of their business.
    @Test(arguments: ["fail(1106)", "m2.running = false; ui.setState({screen: SC.SyncSuccess}); fire('c')"])
    func backgroundSyncAfterAResultStaysSilent(_ end: String) {
        let h = Harness()
        h.run("manual(); begin('SyncGuideOpenMobile'); \(end); tick(100); m2.src = 12; ui.state = {screen: 0}; begin('SyncingOtherMessages'); tick(2000)")
        #expect(h.shown == "nothing")
        h.run("fail(1116); tick(20000)")
        #expect(h.shown == "nothing")
    }

    /// Retry while such a sync runs: it cannot start, so the card stays instead of vanishing or following the wrong sync.
    @Test func retryDuringABackgroundSyncKeepsTheCard() {
        let h = Harness()
        h.run("manual(); begin('SyncGuideOpenMobile'); fail(1106); tick(100); m2.src = 12; m2.running = true; ui.setState({screen: SC.SyncingOtherMessages}); window.__zaloTransfer.respond(true, 'failed'); tick(100)")
        #expect(h.shown == "failed:NO_NETWORK")
        #expect(h.calls == "sync:6")
    }

    /// A quick success that was closed must not turn into a failure when the launch check comes round.
    @Test func launchCheckDoesNotFireAfterAResult() {
        let h = Harness()
        h.run("manual(); begin('SyncingOtherMessages'); m2.running = false; ui.state = {screen: 0}; fire('c'); tick(1000); window.__zaloTransfer.dismiss('finished'); tick(1000)")
        #expect(h.shown == "nothing")
        h.run("tick(60000)")
        #expect(h.shown == "nothing")
        #expect(!h.text("JSON.stringify(posts)").contains("failed"))
    }

    @Test func userCancelReportedByTheOfficialClientIsNotAFailure() {
        let h = Harness()
        h.run("manual(); begin('SyncGuideOpenMobile'); m2.running = false; ui.state = {screen: 0}; fire('b', {errorCode: 1006}); tick(60000)")
        #expect(h.shown == "nothing")
    }

    /// The check after 15 seconds belongs to its own start.
    @Test func launchCheckOfACancelledStartDoesNotFire() {
        let h = Harness()
        h.run("manual(); tick(1000); begin('SyncGuideOpenMobile'); window.__zaloTransfer.respond(false, 'waitingForPhone'); tick(100); window.__zaloTransfer.start(); tick(14500)")
        #expect(h.shown == "nothing")
        h.run("tick(1000)"); #expect(h.shown == "failed")
        // Nor does it end the wait of the next start, which here takes 8 s to run and shows no screen.
        let other = Harness()
        other.run("manual(); tick(10000); begin('SyncGuideOpenMobile'); window.__zaloTransfer.respond(false, 'waitingForPhone'); tick(100); window.__zaloTransfer.start(); tick(8000); m2.running = true; tick(2000)")
        #expect(other.shown.hasPrefix("transferring"))
    }

    @Test func backgroundSyncsStaySilent() {
        let h = Harness()
        h.run("tick(600); m2.src = 12; begin('SyncingOtherMessages'); tick(3000)"); #expect(h.shown == "nothing")
        h.run("fail(1116); tick(20000)"); #expect(h.shown == "nothing")
    }

    // MARK: Cost

    @Test func lateServicesAreFound() {
        let h = Harness("ready = false;")
        h.run("tick(600000); ready = true; tick(30000)")
        #expect(h.text("window.__zaloTransfer.availability().canStart") == "true")
        let late = Harness("ready = false;")
        late.run("tick(600000)")
        #expect(Int(late.text("scans")) ?? 9999 < 350)
    }

    @Test func idleScansAreRare() {
        let h = Harness()
        h.run("tick(2000); scans = 0; tick(3600000)")
        #expect(Int(h.text("scans")) ?? 9999 <= 125)
    }
}
