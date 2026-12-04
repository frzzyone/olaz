import Testing
import Foundation
@testable import Olaz

/// `notification-adapter.js` logs why each new message was or was not notified, with flags only (no ids, no text).
@Suite struct NotificationDecisionLogTests {
    private static let prelude = """
    var __logs = [], __intervals = [];
    window.addEventListener = function () {};
    setInterval = function (f) { __intervals.push(f); return __intervals.length; };
    window.webkit = { messageHandlers: { zstate: { postMessage: function () {} }, zlog: { postMessage: function (m) { __logs.push(m); } } } };
    class EventTarget { dispatchEvent() {} }
    class Event { constructor(type) { this.type = type; } }
    var HTMLMediaElement = function () {}; HTMLMediaElement.prototype.play = function () {};
    var localStorage = { length: 0, key: function () { return null; }, getItem: function () { return null; } };
    var Notifier = function () {};
    Notifier.createNotifyForMessages = function () {}; Notifier.createNotify = function () {};
    Notifier.isEnabled = function () { return true; }; Notifier.setEnabled = function () {};
    Notifier.getPermissionNotifyLevel = function () { return 'granted'; };
    var Sound = { isSetSound: function () { return true; }, setSound: function () {}, hasSetSound: function () { return true; } };
    var Mute = { onMute: function () {}, onUnMute: function () {}, isMuted: function (id) { return id === 'g9muted'; } };
    window.__zaloRequire = {};
    window.__zaloEachExport = function (req, cb) { cb(Notifier); cb(Sound); };
    window.__zaloDI = function () { return [{ instance: Mute }]; };
    window.__zaloStore = { getState: function () { return { user: { userId: 'me' } }; } };
    // The official decision, reduced: muted chats and the active conversation are not notified.
    class Layout {
      constructor() { this.props = { status: { isAppLock: false } }; this.active = {}; }
      _isActive(id) { return !!this.active[id]; }
      _notifyNewMessage(msgs, conv) {
        const last = msgs[msgs.length - 1];
        const peer = last.toUid.indexOf('g') === 0 ? last.toUid : last.fromUid;
        if (Mute.isMuted(conv.userId)) return;
        if (!this._isActive(peer)) Notifier.createNotifyForMessages(msgs, conv);
      }
    }
    var layout = new Layout();
    var document = { querySelectorAll: function () {
      return [{ _reactRootContainer: { _internalRoot: { current: { child: { sibling: { stateNode: layout } } } } } }];
    } };
    function __tick() { __pump(1500); __intervals.forEach(function (f) { f(); }); }
    """

    @Test func eachDecisionIsLoggedWithFlagsOnly() throws {
        let js = ScriptHarness(prelude: Self.prelude)
        js.load("notification-adapter.js")
        js.ctx.evaluateScript("__tick(); __tick();")
        func logs() -> [String] { (js.ctx.evaluateScript("JSON.stringify(__logs)")?.toString()).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [] }
        #expect(logs().contains("[notification] decision hook: on"), "\(logs()) \(js.failures)")

        js.ctx.evaluateScript("layout._notifyNewMessage([{ toUid: 'me', fromUid: 'u123' }], { userId: 'u123' });")
        js.ctx.evaluateScript("layout.active.u123 = true; layout._notifyNewMessage([{ toUid: 'me', fromUid: 'u123' }], { userId: 'u123' });")
        js.ctx.evaluateScript("layout._notifyNewMessage([{ toUid: 'g9muted', fromUid: 'u456' }], { userId: 'g9muted' });")
        let lines = logs().filter { $0.contains("message:") }
        #expect(lines == [
            "[notification] message: 1:1 muted=0 on=1 granted=1 active=0 lock=0 → shown",
            "[notification] message: 1:1 muted=0 on=1 granted=1 active=1 lock=0 → not shown",
            "[notification] message: group muted=1 on=1 granted=1 active=0 lock=0 → not shown",
        ], "\(lines)")
        #expect(!logs().joined().contains("u123") && !logs().joined().contains("g9muted"), "no ids")
        #expect(js.failures.isEmpty, "\(js.failures)")
    }
}
