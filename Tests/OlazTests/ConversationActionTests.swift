import Testing
import Foundation
import SwiftUI
@testable import Olaz

@Suite @MainActor struct ConversationActionTests {
    private func state(_ flags: [String: ConversationActionFlags] = [:], left: [String: ConversationLeaveType] = [:],
                       hidden: Bool = true, markUnread: Bool = true) -> ConversationActionsState {
        var s = ConversationActionsState()
        s.loaded = true
        s.hiddenKnown = true
        s.flags = flags
        s.left = left
        s.hiddenEnabled = hidden
        s.markUnreadEnabled = markUnread
        return s
    }

    private func plan(_ id: String = "c1", _ preset: ConversationMenuPreset = .thread, state s: ConversationActionsState,
                      unread: Int = 0, muted: Bool = false) -> ConversationMenuPlan {
        ConversationMenuPlan.make(id: id, preset: preset, state: s, unread: unread, muted: muted)
    }

    // MARK: snapshot parsing

    @Test func parsesSnapshot() {
        var s = ConversationActionsState()
        s.apply(json: [
            "flags": ["a": 1 | 2, "b": 8 | 16, "c": 0],
            "left": ["g9": "disband"],
            "hidden": ["enabled": true, "hasPin": true, "ids": ["h1"]],
            "markUnread": true,
        ])
        #expect(s.loaded && s.hiddenKnown)
        #expect(s.flags(for: "a") == [.pinned, .archived])
        #expect(s.flags(for: "b") == [.cannotPin, .cannotArchive])
        #expect(s.flags(for: "c").isEmpty && s.flags(for: "zzz").isEmpty)
        #expect(s.left["g9"] == .disband)
        #expect(s.hiddenEnabled && s.hasHiddenPIN && s.markUnreadEnabled)
        #expect(s.isHidden("h1") && s.isPinned("a"))
    }

    // MARK: hidden state published before the rest (item: fail closed)

    @Test func hiddenPartArrivesBeforeTheFullSnapshot() {
        var s = ConversationActionsState()
        #expect(!s.hiddenKnown && !s.loaded)
        // Nothing is known: not even a "hidden" id.
        #expect(!s.isHidden("h1"))
        s.apply(json: ["hidden": ["enabled": true, "hasPin": false, "ids": ["h1", "g2"]]])
        #expect(s.hiddenKnown && !s.loaded)
        #expect(s.isHidden("h1") && s.isHidden("g2") && !s.isHidden("c1"))
        // The full snapshot later keeps what the early part said.
        s.apply(json: ["flags": ["c1": 8], "left": [String: Any](), "hidden": ["enabled": true, "hasPin": true, "ids": ["h1"]]])
        #expect(s.loaded && s.hasHiddenPIN && !s.isHidden("g2"))
    }

    @Test func hiddenFlagAloneHidesAConversation() {
        var s = ConversationActionsState()
        s.apply(json: ["flags": ["x": 4], "hidden": ["enabled": true, "hasPin": true, "ids": [String]()]])
        #expect(s.isHidden("x"))
    }

    // MARK: menu plan (official `ae.render`)

    @Test func plainConversationOffersEverythingInOrder() {
        let p = plan(state: state())
        #expect(p.pin == .pin && p.archive == .moveToOther && p.read == .markUnread && p.mute == .mute && p.hide == .hide)
        #expect(p.canDelete && p.showsLabel)
    }

    @Test func pinStates() {
        #expect(plan(state: state(["c1": .pinned])).pin == .unpin)
        // Unpin stays offered when "cannot pin" is set (e.g. its last message is gone).
        #expect(plan(state: state(["c1": [.pinned, .cannotPin]])).pin == .unpin)
        #expect(plan(state: state(["c1": .cannotPin])).pin == nil)
        // "Khác" while pinning there is off: neither item.
        #expect(plan(state: state(["c1": [.archived, .noPinMenu, .pinned]])).pin == nil)
    }

    @Test func archiveItem() {
        #expect(plan(state: state(["c1": .archived])).archive == .moveToFocus)
        #expect(plan(state: state(["c1": .cannotArchive])).archive == nil)
    }

    @Test func readItem() {
        let s = state()
        #expect(plan(state: s, unread: 3).read == .markRead)
        #expect(plan(state: state(["c1": .unreadMark])).read == .markRead)
        #expect(plan(state: s).read == .markUnread)
        #expect(plan(state: state(markUnread: false)).read == nil)
        // Not for hidden chats and not for My Cloud.
        #expect(plan(state: state(["c1": .hidden]), unread: 2).read == nil)
        #expect(plan("me", state: state(["me": .cannotDelete]), unread: 2).read == nil)
    }

    @Test func muteItem() {
        #expect(plan(state: state(["c1": .cannotMute])).mute == nil)
        // A muted conversation can always be un-muted.
        #expect(plan(state: state(["c1": .cannotMute]), muted: true).mute == .unmute)
        #expect(plan(state: state(), muted: true).mute == .unmute)
    }

    @Test func hideItem() {
        #expect(plan(state: state(["c1": .cannotHide])).hide == nil)
        #expect(plan(state: state(["c1": .hidden])).hide == .unhide)
        // Official: an OA / My Cloud gets no hide item, a hidden one still gets unhide.
        #expect(plan(state: state(["c1": [.hidden, .cannotHide]])).hide == .unhide)
        #expect(plan(state: state(hidden: false)).hide == nil)
    }

    @Test func myCloudCannotBeDeleted() {
        let p = plan("me", state: state(["me": [.cannotDelete, .cannotMute, .cannotHide]]))
        #expect(!p.canDelete && p.mute == nil && p.hide == nil)
    }

    @Test func leftGroupOffersOnlyDelete() {
        let s = state(["g1": []], left: ["g1": .kick])
        let thread = plan("g1", state: s)
        #expect(thread.canDelete && thread.pin == nil && thread.archive == nil && thread.mute == nil && thread.hide == nil && !thread.showsLabel)
        #expect(plan("g1", .chatBox, state: s).isEmpty)
    }

    @Test func chatBoxPresetHasNoArchiveReadOrDelete() {
        let p = plan("c1", .chatBox, state: state(), unread: 4)
        #expect(p.archive == nil && p.read == nil && !p.canDelete)
        #expect(p.pin == .pin && p.mute == .mute && p.hide == .hide && p.showsLabel)
    }

    // MARK: hidden-chat lock (the bypass belongs to the one conversation opened with the PIN)

    @Test func unlockIsScopedToOneConversation() {
        let engine = ZaloEngine()
        engine.conversationActions.apply(json: ["hidden": ["enabled": true, "hasPin": true, "ids": ["h1", "h2"]]])
        #expect(engine.isConversationLocked("h1") && engine.isConversationLocked("h2") && !engine.isConversationLocked("c1"))
        // A PIN search lists the hidden chats but opens none of them.
        engine.conversationUI.setPinSearch(["h1", "h2"])
        #expect(engine.isConversationLocked("h1") && engine.isConversationLocked("h2"))
        // Opening one result unlocks that one only.
        #expect(engine.unlockFromPINSearch("h1"))
        #expect(!engine.isConversationLocked("h1") && engine.isConversationLocked("h2"))
        // A conversation that was not in the search results can't be unlocked this way.
        #expect(!engine.unlockFromPINSearch("h3"))
        // Moving on to another conversation drops it.
        engine.conversationUI.dropUnlock()
        #expect(engine.isConversationLocked("h1"))
    }

    @Test func newUnlockReplacesTheOldOne() {
        let engine = ZaloEngine()
        engine.conversationActions.apply(json: ["hidden": ["enabled": true, "hasPin": true, "ids": ["h1", "h2"]]])
        engine.unlockHiddenConversation("h1")
        engine.unlockHiddenConversation("h2")
        #expect(engine.isConversationLocked("h1") && !engine.isConversationLocked("h2"))
    }

    @Test func relockClearsUnlockAndSearch() {
        let engine = ZaloEngine()
        engine.conversationActions.apply(json: ["hidden": ["enabled": true, "hasPin": true, "ids": ["h1"]]])
        engine.conversationUI.setPinSearch(["h1"])
        _ = engine.unlockFromPINSearch("h1")
        engine.conversationUI.relock()
        #expect(engine.isConversationLocked("h1") && engine.conversationUI.pinSearchIds.isEmpty)
    }

    @Test func hidingRemovesTheUnlock() {
        let ui = ConversationActionUI()
        ui.unlock("c1")
        ui.remove(["c1"])
        #expect(!ui.isUnlocked("c1") && ui.removal?.ids == ["c1"])
    }

    @Test func logoutResetsEverything() {
        let engine = ZaloEngine()
        engine.conversationActions.apply(json: ["flags": ["a": 1], "hidden": ["enabled": true, "hasPin": true, "ids": ["h1"]]])
        engine.conversationPrompt = .hide(id: "a")
        engine.unlockHiddenConversation("h1")
        engine.conversationUI.show(.success, "x")
        engine.conversationUI.remove(["h1"])
        engine.resetConversationActions()
        #expect(engine.conversationActions == ConversationActionsState())
        #expect(engine.conversationPrompt == nil)
        #expect(engine.conversationUI.unlockedId == nil && engine.conversationUI.toast == nil && engine.conversationUI.removal == nil)
    }

    /// Zalo's call helper runs from the start. Counted as a call, it kept a chat that was locked open in the official client.
    @Test func onlyACallIsACall() {
        let engine = ZaloEngine()
        engine.call.nativeRunning = true
        #expect(!engine.isInCall)
        engine.handleCall(event: .callState("free"))
        #expect(!engine.isInCall)
        // Whatever is not "free" is a call, as the official client has it (`setCallRuning`).
        for state in ["incall", "calling", "new-state"] { engine.handleCall(event: .callState(state)); #expect(engine.isInCall) }
        engine.handleCall(event: .helperUnavailable("gone"))
        #expect(!engine.isInCall, "a helper that is gone calls nobody")
        engine.call.busy = true
        #expect(engine.isInCall)
        engine.call.busy = false
        engine.call.incoming = .init(name: "An", avatar: nil, group: false)
        #expect(engine.isInCall)
    }

    @Test func theOpenChatFollowsItsLock() {
        let engine = ZaloEngine()
        engine.call.nativeRunning = true
        engine.openConversation("h1")
        #expect(engine.lockStep(for: "h1") == .none, "nothing is known yet")
        engine.conversationActions.hiddenKnown = true
        #expect(engine.lockStep(for: "h1") == .none && engine.lockStep(for: nil) == .none)
        engine.conversationActions.hiddenIds = ["h1"]
        #expect(engine.lockStep(for: "h1") == .close)
        #expect(engine.lockStep(for: "c1") == .close && engine.lockStep(for: nil) == .close, "it goes by the chat that is open, whatever is selected")
        // Not under a call; once it is over.
        engine.call.busy = true
        #expect(engine.lockStep(for: "h1") == .none)
        engine.call.busy = false
        #expect(engine.lockStep(for: "h1") == .close)
        engine.conversationUI.unlock("h1")
        #expect(engine.lockStep(for: "h1") == .none)
        // Closed, and then not hidden any more (here or on another device): it opens again by itself.
        engine.conversationUI.relock()
        engine.closeConversation()
        #expect(engine.lockStep(for: "h1") == .none)
        engine.conversationActions.hiddenIds = []
        #expect(engine.lockStep(for: "h1") == .open)
    }

    // MARK: Show in chat

    @Test func nothingIsShownOfALockedChat() async {
        let engine = ZaloEngine()
        #expect(!engine.mayShowMessages(of: "h1"), "any chat could be hidden")
        engine.conversationActions.hiddenKnown = true
        engine.conversationActions.hiddenIds = ["h1"]
        #expect(!engine.mayShowMessages(of: "h1") && engine.mayShowMessages(of: "c1"))
        engine.conversationUI.unlock("h1")
        #expect(engine.mayShowMessages(of: "h1"))
        #expect(await engine.showMessage("1", in: "h1") == .failed, "no client")
    }

    @Test func whatAJumpCameTo() {
        func outcome(_ json: [String: Any]?) -> ZaloEngine.ShowOutcome { .init(json: json) }
        #expect(outcome(["state": "shown", "id": "7"]) == .shown("7") && outcome(["state": "shown", "id": "7"]).notice == nil)
        #expect(outcome(["state": "gone"]) == .gone && outcome(["state": "gone"]).notice != nil)
        for json in [["state": "busy"], ["state": "failed"], ["state": "shown"], nil] as [[String: Any]?] { #expect(outcome(json) == .failed && outcome(json).notice != nil) }
    }

    @Test func theChatIsToldApartFromTheNewest() {
        let engine = ZaloEngine()
        func merge(_ away: Any?) { engine.handleChat(state: ["chat": ["convId": "c1", "messages": [], "away": away as Any]]) }
        merge(true); #expect(engine.awayFromNewest == ["c1"])
        merge(nil); #expect(engine.awayFromNewest == ["c1"], "not said: not changed")
        merge(false); #expect(engine.awayFromNewest.isEmpty)
    }

    /// After a send the official list keeps only its newest 15: the rows above stay on screen, and its pages that bring them back
    /// count as pages that arrived.
    @Test func aTrimAfterSendingKeepsTheOlderRows() {
        let engine = ZaloEngine()
        func msg(_ i: Int) -> [String: Any] { ["id": "\(i)", "date": NSNumber(value: 1_000_000 + i * 1000), "kind": ["type": "text"]] }
        func merge(_ m: [[String: Any]], removed: [String] = [], reset: Bool = false, grew: Bool = false) {
            engine.handleChat(state: ["chat": ["convId": "c1", "messages": m, "removed": removed, "reset": reset, "grew": grew]])
        }
        func ids() -> [String] { engine.messages["c1"]?.map(\.id) ?? [] }
        merge((1...60).map(msg), reset: true)
        merge([msg(61)], removed: (1...46).map(String.init))
        #expect(ids() == (1...61).map(String.init))
        merge((32...46).map(msg), grew: true)
        #expect(engine.historyTicks["c1"] == 1, "a page of rows already shown")
        merge([], removed: ["5", "7"])
        #expect(!ids().contains("5") && !ids().contains("7") && ids().count == 59, "deleted")
        merge([], removed: ["1"])
        #expect(ids().first == "2", "one deleted")
        merge([msg(62)], grew: true)
        #expect(engine.historyTicks["c1"] == 1, "a new message is no page")
        engine.handleChat(state: ["chat": ["convId": "c1", "messages": [], "removed": ["2", "3"], "away": true]])
        #expect(ids().first == "4", "away from the newest the list is a window: no gap left in it")
    }

    @Test func showingAMessageOpensItsChat() {
        let shell = ShellModel()
        shell.destination = .friends
        shell.show(message: "7", in: "c1")
        #expect(shell.selection == "c1" && shell.destination == .inbox && shell.showInChat?.message == "7" && shell.showInChat?.conversation == "c1")
        // In the list it is in, the list stays.
        shell.destination = .unread
        shell.show(message: "8", in: "c1")
        #expect(shell.destination == .unread && shell.showInChat?.message == "8")
        shell.reset()
        #expect(shell.showInChat == nil)
    }

    /// Nothing but the engine has to be there: the window may be closed.
    @Test func aLockedChatIsClosedWithoutAWindow() async throws {
        let engine = ZaloEngine()
        engine.watchLock()
        engine.conversationActions.hiddenKnown = true
        engine.openConversation("h1")
        engine.call.busy = true
        engine.conversationActions.hiddenIds = ["h1"]
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.openConversationId == "h1", "not under a call")
        engine.call.busy = false
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.openConversationId == nil)
        // And again: it keeps watching.
        engine.conversationUI.unlock("h1")
        engine.openConversation("h1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.openConversationId == "h1")
        engine.conversationUI.relock()
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.openConversationId == nil)
    }

    @Test func notificationsOfAChatThatIsInThePast() {
        let engine = ZaloEngine()
        engine.openConversation("c1")
        #expect(engine.conversationOnScreen == "c1")
        engine.awayFromNewest = ["c1"]
        #expect(engine.conversationOnScreen == nil, "its new messages are not on screen")
    }

    @Test func aRequestToShowAMessageExpires() {
        let shell = ShellModel()
        shell.show(message: "7", in: "c1")
        #expect(shell.takeShowRequest(for: "c2") == nil && shell.takeShowRequest(for: "c1") == "7" && shell.takeShowRequest(for: "c1") == nil)
        shell.show(message: "7", in: "c1", at: .now.addingTimeInterval(-61))
        #expect(shell.takeShowRequest(for: "c1") == nil && shell.showInChat == nil, "nobody took it: a PIN that was not entered")
    }

    @Test func resettingThePINRemovesEveryFormerlyHiddenChat() {
        let ui = ConversationActionUI()
        ui.unlock("h1")
        // What `resetHiddenChatPIN` does after the page confirmed: remove all former hidden ids, relock.
        ui.remove(["h1", "h2", "g3"])
        ui.relock()
        #expect(ui.removal?.ids == ["h1", "h2", "g3"] && ui.unlockedId == nil)
    }

    @Test func lateOutcomeIsReportedOnce() {
        let engine = ZaloEngine()
        let late: [String: Any] = ["seq": 1, "ok": true, "text": "Đã chuyển sang mục Khác", "neutral": true, "removedId": ""]
        engine.handleConversationActions(state: ["convActions": ["hidden": ["enabled": false, "hasPin": false, "ids": [String]()], "late": late]])
        #expect(engine.conversationUI.toast?.kind == .neutral && engine.conversationActions.lateSeq == 1)
        let seq = engine.conversationUI.toast?.seq
        engine.handleConversationActions(state: ["convActions": ["late": late]])
        #expect(engine.conversationUI.toast?.seq == seq)
        let deleted: [String: Any] = ["seq": 2, "ok": true, "text": "", "removedId": "c9"]
        engine.handleConversationActions(state: ["convActions": ["late": deleted]])
        #expect(engine.conversationUI.removal?.ids == ["c9"])
    }

    @Test func contactsAndMutesHideHiddenChats() {
        let engine = ZaloEngine()
        #expect(engine.visibleFriends.isEmpty)   // unknown hidden state: nothing leaks
        engine.conversationActions.apply(json: ["hidden": ["enabled": true, "hasPin": true, "ids": ["h1"]]])
        #expect(engine.visibleFriends.isEmpty && engine.visibleGroups.isEmpty)
    }

    // MARK: results

    @Test func actionResultParsing() {
        let ok = ConversationActionResult(json: ["ok": true, "text": "Ghim hội thoại thành công"])
        #expect(ok.ok && ok.text == "Ghim hội thoại thành công" && !ok.full)
        let full = ConversationActionResult(json: ["ok": false, "full": true, "text": ""])
        #expect(!full.ok && full.full)
        let bad = ConversationActionResult(json: ["ok": false, "badPin": true, "text": "x"])
        #expect(bad.badPIN)
        let stale = ConversationActionResult(json: ["ok": false, "pinExists": true, "text": ""])
        #expect(stale.pinExists && !stale.ok)
        #expect(ConversationActionResult(json: ["ok": true, "neutral": true, "text": "x"]).neutral)
        #expect(!ConversationActionResult(json: nil).ok)
        #expect(!ConversationActionResult(json: ["text": "no ok field"]).ok)
    }

    @Test func pinBoardParsing() {
        let board = PinBoard(json: ["tab": 0, "limit": 5, "total": 5, "need": 1, "items": ["a", "b", "c", "d", "e"]])
        #expect(board != nil)
        #expect(board?.items.count == 5)
        // Confirm needs at least one removal (official `isChanged`).
        #expect(board?.freesSlot(removing: 0) == false)
        #expect(board?.freesSlot(removing: 1) == true)
        #expect(PinBoard(json: ["limit": 0]) == nil && PinBoard(json: nil) == nil)
    }

    // MARK: mute status line

    @Test func muteStatusText() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let now = Date(timeIntervalSince1970: 1_792_000_000)
        let soon = MuteInfo(startTime: now.timeIntervalSince1970, duration: 1800)
        #expect(soon.statusText(now: now, calendar: cal).hasPrefix("Đang tắt đến "))
        #expect(!soon.statusText(now: now, calendar: cal).contains("Cho đến"))
        #expect(MuteInfo(startTime: 0, duration: -1).statusText(now: now, calendar: cal) == "Đang tắt cho đến khi được mở lại")
        #expect(MuteDuration.until8AM.title == "Cho đến 8:00 AM")
    }

    // MARK: hidden-chat flow (official SCREEN_POPUP_HIDDEN_CHAT)

    @Test func hideWithoutPINStartsWithIntroduction() {
        var flow = HiddenChatFlow(kind: .hide("c1"), hasPIN: false)
        #expect(flow.screen == .introduce && flow.title == "Ẩn trò chuyện")
        flow.startSettingPIN()
        #expect(flow.screen == .createPIN && flow.takesPIN)
        #expect(flow.submit(pin: "1234") == .none)
        #expect(flow.screen == .confirmPIN)
        // Mismatch stays on the confirmation with the official error.
        #expect(flow.submit(pin: "4321") == .none)
        #expect(flow.screen == .confirmPIN && flow.error == "Mã PIN không đúng. Vui lòng thử lại.")
        #expect(flow.submit(pin: "1234") == .hideWithNewPIN(pin: "1234"))
        #expect(flow.succeeded() && flow.screen == .hideSuccess)
    }

    @Test func hideWithPINAsksForIt() {
        var flow = HiddenChatFlow(kind: .hide("c1"), hasPIN: true)
        #expect(flow.screen == .enterPIN && flow.title == "Nhập mã PIN để ẩn trò chuyện")
        #expect(flow.submit(pin: "0000") == .hide(pin: "0000"))
        flow.fail(HiddenChatFlow.wrongPIN)
        #expect(flow.error == HiddenChatFlow.wrongPIN)
    }

    @Test func stalePINNeverOverwritesTheExistingOne() {
        // Hide flow built while the app believed there was no PIN, but the page says one exists: ask for it.
        var flow = HiddenChatFlow(kind: .hide("c1"), hasPIN: false)
        flow.startSettingPIN()
        _ = flow.submit(pin: "1234")
        #expect(flow.submit(pin: "1234") == .hideWithNewPIN(pin: "1234"))
        flow.pinAlreadyExists()
        #expect(flow.screen == .enterPIN && flow.error == nil)
        // From Settings there is no hide: it says to use "Đổi mã PIN".
        var settings = HiddenChatFlow(kind: .setPIN, hasPIN: false)
        _ = settings.submit(pin: "1234")
        _ = settings.submit(pin: "1234")
        settings.pinAlreadyExists()
        #expect(settings.error == HiddenChatFlow.pinAlreadySet)
    }

    @Test func unhideRespectsBypass() {
        #expect(HiddenChatFlow(kind: .unhide("c1", requiresPIN: true), hasPIN: true).screen == .enterPIN)
        #expect(HiddenChatFlow(kind: .unhide("c1", requiresPIN: false), hasPIN: true).screen == .unhideConfirm)
        var flow = HiddenChatFlow(kind: .unhide("c1", requiresPIN: true), hasPIN: true)
        #expect(flow.submit(pin: "1111") == .unhide(pin: "1111"))
    }

    @Test func openingAHiddenChatVerifiesThePIN() {
        var flow = HiddenChatFlow(kind: .open("c1"), hasPIN: true)
        #expect(flow.title == "Nhập mã PIN để mở trò chuyện")
        #expect(flow.submit(pin: "2222") == .verifyToOpen(pin: "2222"))
    }

    @Test func changePINFlow() {
        var flow = HiddenChatFlow(kind: .changePIN, hasPIN: true)
        #expect(flow.screen == .oldPIN)
        #expect(flow.submit(pin: "1234") == .verifyOld(pin: "1234"))
        flow.oldPINVerified()
        #expect(flow.screen == .newPIN)
        #expect(flow.submit(pin: "5678") == .none && flow.screen == .repeatPIN)
        #expect(flow.submit(pin: "0000") == .none && flow.error != nil)
        flow.back()
        #expect(flow.screen == .newPIN && flow.error == nil)
        _ = flow.submit(pin: "5678")
        #expect(flow.submit(pin: "5678") == .setPIN(pin: "5678", changed: true))
        #expect(flow.succeeded() && flow.screen == .changeSuccess)
    }

    @Test func settingFirstPINFromSettings() {
        var flow = HiddenChatFlow(kind: .setPIN, hasPIN: false)
        #expect(flow.screen == .createPIN)
        _ = flow.submit(pin: "9999")
        #expect(flow.submit(pin: "9999") == .setPIN(pin: "9999", changed: false))
        #expect(flow.succeeded() && flow.screen == .setPINSuccess)
        #expect(HiddenChatFlow(kind: .resetPIN, hasPIN: true).screen == .resetConfirm)
    }
}

// MARK: - Hidden-state gating in the real adapter (JavaScriptCore, fake official modules)

import JavaScriptCore

@Suite struct ConversationActionsAdapterTests {
    /// Fake page: only the hidden-chat manager and the config exist, so the adapter can only post the early `{hidden}` shape.
    /// `key`: the saved hidden-chat record in the store, the signed-in account being `u`.
    private func harness(store: Bool, cfg: String, stored: Bool, key: String = "u_data_config_hidden_chat") -> JSContext {
        let ctx = JSContext()!
        ctx.exceptionHandler = { _, e in Issue.record("JS: \(String(describing: e))") }
        ctx.evaluateScript("""
        var window = this; var location = { pathname: '/index.html' };
        var __now = 1.7e12, __timers = [], posts = [], fetchAsked = 0;
        Date.now = function () { return __now; };
        var setTimeout = function (f, ms) { __timers.push({ f: f, at: __now + (ms || 0) }); return __timers.length; };
        var clearTimeout = function () {}; var setInterval = function () { return 0; };
        function __pump(step) { __now += step; var due = __timers.filter(function (t) { return t.at <= __now; }); __timers = __timers.filter(function (t) { return t.at > __now; }); due.forEach(function (t) { t.f(); }); }
        var localStorage = { _k: \(stored ? "['\(key)']" : "[]"), get length() { return this._k.length; }, key: function (i) { return this._k[i]; } };
        window.webkit = { messageHandlers: { zstate: { postMessage: function (m) { posts.push(m); } }, zlog: { postMessage: function () {} } } };
        var user = { userId: 'u' };
        window.__zaloStore = { getState: function () { return { user: user }; } };
        var manager = {
          _handleSucess: function () {},
          getUidsHiddenChat: function () { return \(store ? "['g77']" : "null"); },
          getPIN: function () { return ''; },
          enableHiddenChat: function () { return \(cfg) ? true : false; },
          isKeyPIN: function () { return false; }, changePIN: function () {}, isThreadHidden: function () { return false; },
          forceGetListHiddenChat: function () { fetchAsked++; }
        };
        var config = { pin_setting: {}, sendToMeId: 'me', enable_hidden_chat: \(cfg) };
        window.__zaloRequire = {};
        window.__zaloDI = function () { return []; };
        window.__zaloEachExport = function (req, cb) { cb(manager); cb(config); };
        """)
        return ctx
    }

    private func load(_ ctx: JSContext, file: StaticString = #filePath) {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Olaz/HostScripts/conversation-actions-adapter.js")
        ctx.evaluateScript(try! String(contentsOf: url, encoding: .utf8))
    }

    private func posts(_ ctx: JSContext) -> Int { Int(ctx.evaluateScript("posts.length")!.toInt32()) }

    @Test func nothingIsPostedWithoutAStore() {
        let ctx = harness(store: false, cfg: "true", stored: true)
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish();")
        #expect(posts(ctx) == 0)
    }

    @Test func nothingIsPostedUntilTheRemoteConfigIsDecided() {
        let ctx = harness(store: true, cfg: "-1", stored: false)
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish();")
        #expect(posts(ctx) == 0)
    }

    @Test func enabledWithoutAFetchedListStaysUnknownAndAsksOnce() {
        let ctx = harness(store: true, cfg: "true", stored: false)
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish(); window.__zaloConvActions.republish();")
        #expect(posts(ctx) == 0)
        #expect(ctx.evaluateScript("fetchAsked")!.toInt32() == 1)
        // The official list arrives (`_handleSucess` runs): now the state is known.
        ctx.evaluateScript("manager._handleSucess({}); __pump(1000);")
        #expect(posts(ctx) == 1)
        let ids = ctx.evaluateScript("JSON.stringify(posts[0].convActions.hidden.ids)")!.toString()
        #expect(ids == "[\"g77\"]")
    }

    @Test func aSavedConfigMakesThePersistedListAuthoritative() {
        let ctx = harness(store: true, cfg: "true", stored: true)
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish();")
        #expect(posts(ctx) >= 1)
        #expect(ctx.evaluateScript("fetchAsked")!.toInt32() == 0)
        #expect(ctx.evaluateScript("typeof posts[0].convActions.epoch")!.toString() == "number")
    }

    /// Another account's record (also one whose id merely ends like ours) says nothing about this account: unknown, and the list is asked for.
    @Test(arguments: ["a_data_config_hidden_chat", "xu_data_config_hidden_chat", "_data_config_hidden_chat"])
    func anotherAccountsRecordIsIgnored(_ key: String) {
        let ctx = harness(store: true, cfg: "true", stored: true, key: key)
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish();")
        #expect(posts(ctx) == 0)
        #expect(ctx.evaluateScript("fetchAsked")!.toInt32() == 1)
        #expect(ctx.evaluateScript("window.__zaloConvActions.hiddenKnown()")!.toBool() == false)
        ctx.evaluateScript("manager._handleSucess({}); __pump(1000);")
        #expect(posts(ctx) == 1 && ctx.evaluateScript("window.__zaloConvActions.hiddenKnown()")!.toBool())
    }

    @Test func noAccountMeansNothingIsKnown() {
        let ctx = harness(store: true, cfg: "true", stored: true)
        ctx.evaluateScript("user = {};")
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish(); manager._handleSucess({}); __pump(1000);")
        #expect(posts(ctx) == 0)
    }

    /// A list fetched for one account does not make the next one's known.
    @Test func aFetchedListBelongsToItsAccount() {
        let ctx = harness(store: true, cfg: "true", stored: false)
        load(ctx)
        ctx.evaluateScript("__pump(1000); manager._handleSucess({}); __pump(1000);")
        #expect(posts(ctx) == 1)
        ctx.evaluateScript("user = { userId: 'v' }; window.__zaloConvActions.republish();")
        #expect(posts(ctx) == 1 && ctx.evaluateScript("fetchAsked")!.toInt32() == 2)
    }

    /// A fetch that failed is asked again, ever more slowly: a stale record no longer stands in for it.
    @Test func aFailedFetchIsAskedAgainWithBackoff() {
        let ctx = harness(store: true, cfg: "true", stored: false)
        load(ctx)
        let asked = { (seconds: Int) -> Int32 in
            ctx.evaluateScript("__now += \(seconds) * 1000; window.__zaloConvActions.republish(); window.__zaloConvActions.republish();")
            return ctx.evaluateScript("fetchAsked")!.toInt32()
        }
        #expect(asked(0) == 1 && asked(9) == 1 && asked(2) == 2 && asked(15) == 2 && asked(6) == 3 && asked(41) == 4)
        // Never slower than every five minutes.
        #expect(asked(86400) == 5 && asked(86400) == 6 && asked(86400) == 7 && asked(299) == 7 && asked(2) == 8)
        #expect(posts(ctx) == 0)
    }

    @Test func featureOffIsKnownImmediately() {
        let ctx = harness(store: true, cfg: "false", stored: false)
        load(ctx)
        ctx.evaluateScript("__pump(1000); window.__zaloConvActions.republish();")
        #expect(posts(ctx) >= 1)
        #expect(ctx.evaluateScript("posts[0].convActions.hidden.enabled")!.toBool() == false)
    }

    @Test func republishPostsTheSameStateAgain() {
        let ctx = harness(store: true, cfg: "false", stored: false)
        load(ctx)
        ctx.evaluateScript("window.__zaloConvActions.republish();")
        let first = posts(ctx)
        ctx.evaluateScript("window.__zaloConvActions.republish();")
        #expect(posts(ctx) == first + 1)
    }
}

@Suite @MainActor struct HiddenLockTimingTests {
    @Test func stallIsDeclaredAfterTheLimit() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(!HiddenStateGuard.isStalled(waitingSince: nil, now: start))
        #expect(!HiddenStateGuard.isStalled(waitingSince: start, now: start.addingTimeInterval(HiddenStateGuard.stallLimit - 1)))
        #expect(HiddenStateGuard.isStalled(waitingSince: start, now: start.addingTimeInterval(HiddenStateGuard.stallLimit)))
        #expect(HiddenStateGuard.stalledMessage == "Không đọc được trạng thái trò chuyện ẩn — đang thử lại")
    }

    @Test func stalledStateKeepsEverythingLocked() {
        let engine = ZaloEngine()
        // Never published: nothing is known, nothing is visible, nothing is counted.
        #expect(!engine.conversationActions.hiddenKnown)
        #expect(engine.visibleFriends.isEmpty && engine.visibleGroups.isEmpty && engine.visibleConversations.isEmpty)
    }

    @Test func relockOnlyAfterARealAbsence() {
        // The ZaloCall helper taking focus is a short focus loss.
        #expect(!HiddenStateGuard.shouldRelock(inactiveFor: 5))
        #expect(!HiddenStateGuard.shouldRelock(inactiveFor: 59.9))
        #expect(HiddenStateGuard.shouldRelock(inactiveFor: 60))
    }

    @Test func newPageEpochRestartsTheLateSequence() {
        let engine = ZaloEngine()
        func late(epoch: Int, seq: Int, text: String) -> [String: Any] {
            ["convActions": ["epoch": epoch, "hidden": ["enabled": false, "hasPin": false, "ids": [String]()],
                             "late": ["seq": seq, "ok": true, "text": text, "removedId": ""]]]
        }
        engine.handleConversationActions(state: late(epoch: 100, seq: 1, text: "một"))
        #expect(engine.conversationUI.toast?.text == "một")
        // The same epoch and seq again (a replay): ignored.
        engine.handleConversationActions(state: late(epoch: 100, seq: 1, text: "lặp"))
        #expect(engine.conversationUI.toast?.text == "một")
        // The page reloaded: its seq starts at 1 again but the epoch differs.
        engine.handleConversationActions(state: late(epoch: 200, seq: 1, text: "hai"))
        #expect(engine.conversationUI.toast?.text == "hai")
    }

    @Test func lockedChatRefusesBannerReplies() {
        #expect(NotificationPolicy.refusesReply(hiddenStateKnown: false, conversationLocked: false))
        #expect(NotificationPolicy.refusesReply(hiddenStateKnown: true, conversationLocked: true))
        #expect(!NotificationPolicy.refusesReply(hiddenStateKnown: true, conversationLocked: false))
    }

    @Test func newlyHiddenChatsLoseTheirBanners() {
        #expect(NotificationPolicy.newlyHidden(old: ["a"], new: ["a", "b", "g1"]) == ["b", "g1"])
        #expect(NotificationPolicy.newlyHidden(old: ["a"], new: []).isEmpty)
    }
}

/// zCloud lists media by conversation: it too must wait for the account's hidden chats.
@Suite struct CloudHiddenChatTests {
    @Test func nothingIsListedUntilTheHiddenChatsAreKnown() {
        let h = ScriptHarness(prelude: """
        var webkit = { messageHandlers: { zstate: { postMessage: function () {} }, zlog: { postMessage: function () {} } } };
        var one = function () { var c = function () {}; c.getInstance = function () { return new c(); };
          Array.prototype.forEach.call(arguments, function (m) { c.prototype[m] = async function () { asked++; return []; }; }); return c; };
        var asked = 0, dec = function () {}; dec.instance = function () { return { decryptCloudInfo: function () {} }; };
        var hidden = { enableHiddenChat: function () { return true; }, isThreadHidden: function () { return false; }, getUidsHiddenChat: function () { return []; } };
        var mods = { qwfD: { a: one('usage', 'getCloudUsageByConversation') }, '/1VS': { CloudService: one('filterAndSort', 'downloadWithMultiSrc', 'getCloudItem') },
          t9fU: { CloudConfigv2: one('isPaidUser', 'isFreev2') }, tP1L: { a: { getCloudSettings: function () {}, getUsageZCloudV2: function () {} } }, Ivja: { a: dec },
          xn9U: { a: one('getFullPackageName', 'getInfo') }, bWos: { a: { getzCloudCachePath: function () {}, getConversationIdFromCloudItem: function () {} } },
          FDxV: { a: function () { return 'Download by cloud item'; }, b: function () {} }, u4F8: { zCloudPlans: {}, CLOUD_EVENT_TYPES: {} },
          '1pet': { MSG_PHOTO: 1, MSG_VIDEO: 2, MSG_FILE: 3, MSG_VOICE: 4 }, EFQ6: { a: hidden } };
        window.__zaloRequire = { c: {} };
        Object.keys(mods).forEach(function (k) { window.__zaloRequire.c[k] = { exports: mods[k] }; });
        window.__zaloStore = { getState: function () { return { user: { userId: 'u' } }; } };
        window.__zaloEachExport = function () {}; window.__zaloDI = function () { return []; };
        """)
        h.load("zcloud-adapter.js")
        h.ctx.evaluateScript("__now += 1000")
        let listed = { h.run("l", "window.__zaloCloud.list({})", steps: 3, step: 10) }
        for setup in ["", "window.__zaloConvActions = {}", "window.__zaloConvActions = { hiddenKnown: function () { return false; } }"] {
            h.ctx.evaluateScript(setup)
            #expect((listed()?["error"] as? String ?? "").contains("trò chuyện ẩn"), "\(setup)")
        }
        #expect(h.number("asked") == 0)
        h.ctx.evaluateScript("window.__zaloConvActions = { hiddenKnown: function () { return true; } }")
        #expect(listed()?["error"] == nil && h.number("asked") == 1 && h.failures.isEmpty)
    }
}

@Suite struct ReadWhileAwayTests {
    /// A message in the open chat is not read while another app is in front (the window still counts as `.active`).
    @Test func readOnlyWhenOlazIsInFront() {
        #expect(ChatView.mayMarkRead(scene: .active, appActive: true, open: true, away: false))
        #expect(!ChatView.mayMarkRead(scene: .active, appActive: false, open: true, away: false))
        #expect(!ChatView.mayMarkRead(scene: .background, appActive: true, open: true, away: false))
        #expect(!ChatView.mayMarkRead(scene: .active, appActive: true, open: false, away: false))
        #expect(!ChatView.mayMarkRead(scene: .active, appActive: true, open: true, away: true))
    }
}

@Suite @MainActor struct TypingRedrawTests {
    /// The official manager says "typing" again and again: only a change is written, since every reader of every chat redraws on a write.
    @Test func typingAgainChangesNothing() {
        let engine = ZaloEngine()
        func typing(_ name: String) { engine.handleChat(state: ["typing": ["convId": "c1", "name": name]]) }
        typing("An")
        final class Count: @unchecked Sendable { var n = 0 }
        let writes = Count()
        withObservationTracking { _ = engine.typing } onChange: { writes.n += 1 }
        typing("An")
        #expect(writes.n == 0)
        typing("Bình")
        #expect(writes.n == 1 && engine.typing["c1"] == "Bình")
    }
}
