import Testing
import AppKit
import SwiftUI
@testable import Olaz

// A send that never settles must not hold up, or later disturb, the sends after it; its text must not be lost. Every fixture is synthetic.

// MARK: - chat-adapter.js on a fake clock

@Suite struct SendChainScriptTests {
    /// Sends go to `cc`: `log` records what reached it, `quoted` the banner a send went out with. Text or quote "hang…" does not settle until
    /// `release[text]()`.
    private func harness() -> ScriptHarness {
        let h = ScriptHarness(prelude: """
        var webkit = { messageHandlers: { zstate: { postMessage: function () {} }, zlog: { postMessage: function () {} } } };
        var msg = function (id) { return { msgId: id, cliMsgId: id, fromUid: 'u2', toUid: 'me1', msgType: 1, status: 1, message: id, sendDttm: 1.7e12 }; };
        var convs = { u2: { messages: [msg('hangQuote'), msg('q1'), msg('q2')], msgList: {} }, u3: { messages: [], msgList: {} } };
        window.__zaloStore = { getState: function () { return { user: { userId: 'me1' }, conversations: { alls: convs } }; }, subscribe: function () {}, dispatch: function () {} };
        var loader = { cacheMessageLoader: new Map(), getLastMessagesForConversation: async function () {} };
        var typing = { mapIdTyping: {}, addItemTyping: function () {}, removeItemTyping: function () {} };
        var reactCache = { generateReactMsg: function () {}, updateReactionListener: null, addUpdateReactListener: function () {}, getMessageReactions: async function () { return {}; }, getIconMap: function () { return {}; } };
        var reactSender = { sendQueue: [], sendReaction: function () {} };
        var cfg = { stickerUrl: 'https://s/', sendToMeId: 'cloud1' };
        var log = [], banner = null, release = {}, slow = {};
        var settle = function (name, f) {
          if (name.indexOf('hang') !== 0 && !slow[name]) { f(); return Promise.resolve(); }
          return new Promise(function (r) { release[name] = function () { f(); r(); }; });
        };
        var cc = {
          convId: 'u2', _getConversationInfo: function (id) { return { userId: id || 'u2' }; },
          _quoteBannerData: { _clear: function () { banner = null; } },
          _replyMessage: function (m) { return settle(m.msgId, function () { banner = m.msgId; }); },
          _processSendMessage: function (type, text, mentions, quoted, a, info) { log.push(info.userId + ':' + text + (quoted ? '>' + banner : banner ? '!' + banner : '')); return settle(text, function () {}); }
        };
        var chat = { broadCastMessage: function () {}, chatboxController: cc };
        var opener = { openConversation: async function () {}, conversationWillOpen: function () {}, closeConversation: async function () {}, sidebar: { getSelectedId: function () { return 'u2'; } } };
        var io = { getFriendManagerModule: async function () { return { default: { getDName: function () { return ''; }, getAvatar: function () { return ''; } } }; }, getGroupManagerModule: async function () { return { default: {} }; } };
        window.__zaloRequire = { c: {} };
        window.__zaloDI = function () { return [{ instance: chat }, { instance: opener }, { instance: io }]; };
        window.__zaloEachExport = function (req, visit) { [loader, typing, reactCache, reactSender, cfg].forEach(function (ex) { visit(ex, 'x'); }); };
        """)
        h.load("chat-adapter.js")
        h.start("ready", "window.__zaloChat.markRead('u2')")
        h.pump(steps: 20, step: 200)
        return h
    }

    private func send(_ h: ScriptHarness, _ slot: String, _ text: String, to id: String = "u2", quoting: String? = nil) {
        h.start(slot, "window.__zaloChat.sendText('\(id)', '\(text)', \(quoting.map { "'\($0)'" } ?? "null"))")
        h.pump(steps: 5, step: 100)
    }

    private func status(_ h: ScriptHarness, _ slot: String) -> String { h.text("String(__results['\(slot)'])") }
    private func log(_ h: ScriptHarness) -> String { h.text("log.join(' ')") }

    @Test func aStuckSendReleasesTheOthersWithinAMinute() {
        let h = harness()
        send(h, "a", "hang1")
        send(h, "b", "two", to: "u3")
        h.pump(steps: 50, step: 1000)
        #expect(status(h, "a") == "undefined" && status(h, "b") == "undefined" && log(h) == "u2:hang1")
        h.pump(steps: 15, step: 1000)
        #expect(status(h, "a") == "\"unconfirmed\"" && status(h, "b") == "\"sent\"" && log(h) == "u2:hang1 u3:two")
        // The late answer sends nothing again.
        h.ctx.evaluateScript("release.hang1()")
        h.pump(steps: 5, step: 1000)
        #expect(status(h, "a") == "\"unconfirmed\"" && log(h) == "u2:hang1 u3:two" && h.failures.isEmpty)
    }

    @Test func aStuckSendsLateAnswerLeavesANewerReplyAlone() {
        let h = harness()
        send(h, "a", "hang1", quoting: "q1")
        h.pump(steps: 62, step: 1000)
        #expect(h.text("String(banner)") == "null", "its banner goes with it")
        h.ctx.evaluateScript("slow.two = true")
        send(h, "b", "two", quoting: "q2")
        h.ctx.evaluateScript("release.hang1()")
        h.pump(steps: 5, step: 100)
        #expect(h.text("String(banner)") == "q2", "the newer reply is still being sent")
        h.ctx.evaluateScript("release.two()")
        h.pump(steps: 5, step: 100)
        #expect(status(h, "b") == "\"sent\"" && log(h) == "u2:hang1>q1 u2:two>q2" && h.text("String(banner)") == "null")
    }

    @Test func aQuoteThatNeverOpensSendsNothingLater() {
        let h = harness()
        send(h, "a", "one", quoting: "hangQuote")
        h.pump(steps: 62, step: 1000)
        #expect(status(h, "a") == "\"error\"", "it never reached the official send: it failed, and it will not go out later")
        h.ctx.evaluateScript("release.hangQuote()")
        h.pump(steps: 5, step: 1000)
        #expect(log(h) == "" && h.text("String(banner)") == "null")
        send(h, "b", "two")
        #expect(status(h, "b") == "\"sent\"" && log(h) == "u2:two")
    }

    @Test func aLateQuoteDoesNotReplaceTheNewerOne() {
        let h = harness()
        send(h, "a", "one", quoting: "hangQuote")
        h.pump(steps: 62, step: 1000)
        // The next reply is opening its own quote when the old one lands.
        h.ctx.evaluateScript("slow.q2 = true")
        send(h, "b", "two", quoting: "q2")
        h.ctx.evaluateScript("slow.q2 = false; var late = release.q2; release.q2 = null; late(); release.hangQuote();")
        h.pump(steps: 5, step: 100)
        #expect(status(h, "b") == "\"sent\"" && log(h) == "u2:two>q2" && h.text("String(banner)") == "null")
    }

    @Test func aLateQuoteDoesNotStickToAPlainSend() {
        let h = harness()
        send(h, "a", "one", quoting: "hangQuote")
        h.pump(steps: 62, step: 1000)
        // The next send, a plain one, is still waiting for its chat box when the old quote lands.
        h.ctx.evaluateScript("chat.chatboxController = null")
        send(h, "b", "two")
        h.ctx.evaluateScript("release.hangQuote()")
        h.pump(steps: 2, step: 100)
        h.ctx.evaluateScript("chat.chatboxController = cc")
        h.pump(steps: 10, step: 100)
        #expect(status(h, "b") == "\"sent\"" && log(h) == "u2:two")
    }

    @Test func sendsThatWaitedTooLongFailInsteadOfGoingOutLate() {
        let h = harness()
        for i in 1...4 { send(h, "s\(i)", "hang\(i)") }
        h.pump(steps: 200, step: 1000)
        #expect(["s1", "s2"].map { status(h, $0) } == ["\"unconfirmed\"", "\"unconfirmed\""])
        #expect(["s3", "s4"].map { status(h, $0) } == ["\"error\"", "\"error\""])
        #expect(log(h) == "u2:hang1 u2:hang2")
        send(h, "s5", "five")
        #expect(status(h, "s5") == "\"sent\"")
    }

    @Test func ordinarySendsKeepTheirOrderAndTheirFailures() {
        let h = harness()
        h.ctx.evaluateScript("var original = cc._processSendMessage; cc._processSendMessage = function (t, text) { if (text === 'bad') throw new Error('x'); return original.apply(cc, arguments); };")
        send(h, "a", "one", quoting: "q1")
        send(h, "b", "bad", quoting: "q2")
        send(h, "c", "three")
        h.pump(steps: 5, step: 100)
        #expect(["a", "b", "c"].map { status(h, $0) } == ["\"sent\"", "\"error\"", "\"sent\""])
        #expect(log(h) == "u2:one>q1 u2:three")
        // Minutes later nothing has changed.
        h.pump(steps: 5, step: 60000)
        #expect(["a", "b", "c"].map { status(h, $0) } == ["\"sent\"", "\"error\"", "\"sent\""] && h.failures.isEmpty)
    }
}

// MARK: - What Swift makes of the answer

@Suite struct SendOutcomeTests {
    @Test func noAnswerIsNeverAPlainFailure() {
        #expect(SendTextOutcome(answer: JSBox(value: "sent")) == .sent)
        #expect(SendTextOutcome(answer: JSBox(value: "unconfirmed")) == .unconfirmed)
        // The page went away, or did not answer in time: it may have been sent.
        #expect(SendTextOutcome(answer: JSBox(value: nil)) == .unconfirmed && SendTextOutcome(answer: nil) == .unconfirmed)
        for status in ["error", "not-open", "not-ready", "missing"] { #expect(SendTextOutcome(answer: JSBox(value: status)) == .failed) }
    }

    @Test func unconfirmedTextComesBackWithItsOwnNotice() {
        var store = FailedDraftStore()
        store.stash(ComposerDraft(text: "a"), for: "c1", unconfirmed: true)
        let first = store.takeWithNotice(for: "c1")
        #expect(first?.draft.text == "a" && first?.notice == true && first?.unconfirmed == true)
        // Merged with a plain failure it stays the careful one; afterwards the mark is gone.
        store.stash(ComposerDraft(text: "a"), for: "c1", unconfirmed: true)
        store.stash(ComposerDraft(text: "b"), for: "c1")
        #expect(store.takeWithNotice(for: "c1")?.unconfirmed == true)
        store.stash(ComposerDraft(text: "c"), for: "c1")
        #expect(store.takeWithNotice(for: "c1")?.unconfirmed == false)
        // A caller that only hears "not sent" (the banner's reply) still gets the careful notice.
        store.noteUnconfirmed("c2")
        store.stash(ComposerDraft(text: "d"), for: "c2")
        #expect(store.takeWithNotice(for: "c2")?.unconfirmed == true)
    }

    /// A send that was in flight at logout is answered afterwards: its text belongs to the previous account.
    @Test func textOfThePreviousAccountIsNotStashed() {
        var store = FailedDraftStore()
        let before = store.saved
        store.stash(ComposerDraft(text: "a"), for: "c1", from: before)
        #expect(store.has("c1"))
        store = FailedDraftStore()
        store.stash(ComposerDraft(text: "b"), for: "c1", unconfirmed: true, from: before)
        store.noteUnconfirmed("c1", from: before)
        #expect(!store.has("c1") && store.revision == 0)
        store.stash(ComposerDraft(text: "c"), for: "c1", from: store.saved)
        #expect(store.takeWithNotice(for: "c1")?.unconfirmed == false)
    }

    @MainActor @Test func withoutAPageNothingWasSent() async {
        let engine = ZaloEngine()
        #expect(await engine.sendTextOutcome("x", to: "c1") == .failed)
        #expect(await engine.sendText("x", to: "c1") == false)
        #expect(await engine.sendTextOutcome("  ", to: "c1") == .sent)
    }

    @Test func aPartialShareSaysSo() {
        #expect(ComposerOutcome(sent: 3, unconfirmed: 0, of: 3) == .done)
        #expect(ComposerOutcome(sent: 0, unconfirmed: 0, of: 2) == .failed(ComposerOutcome.genericFailure))
        #expect(ComposerOutcome(sent: 2, unconfirmed: 0, of: 3) == .pending("Đã gửi tới 2/3 hội thoại."))
        #expect(ComposerOutcome(sent: 2, unconfirmed: 1, of: 3) == .pending(CardActionOutcome.noAnswerText))
    }
}

// MARK: - Drafts

@Suite(.serialized) @MainActor struct ConversationDraftTests {
    /// The real chat pane in an off-screen window, one conversation at a time as the shell shows them.
    @MainActor @Observable final class Stage { var id: String? = "c1" }

    private struct Pane: View {
        let stage: Stage
        var body: some View {
            if let id = stage.id {
                ChatView(conversation: .init(id: id, isGroup: true, name: id, avatar: nil, pinned: false, members: 2, unread: 0, preview: nil)).id(id)
            }
        }
    }

    @MainActor private final class Host {
        let engine = ZaloEngine(), stage = Stage(), window: NSWindow
        init() {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Pane(stage: stage).environment(engine).environment(ShellModel()))
        }
        /// Yields the main actor between passes: other suites wait on it too.
        func settle() async { for _ in 0..<8 { window.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(15)) } }
        func show(_ id: String?) async { stage.id = id; await settle() }
        var field: ComposerTextView.FieldTextView? {
            func find(_ view: NSView) -> ComposerTextView.FieldTextView? {
                (view as? ComposerTextView.FieldTextView) ?? view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }
        func type(_ text: String) async { field?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)); await settle() }
    }

    /// Return, then the next key or an inline prediction (marked text) before SwiftUI redraws: only the new text is in the box, and the sent
    /// text is not a draft again.
    @Test(arguments: [false, true]) func returnEmptiesTheBoxBeforeTheNextKey(marked: Bool) async throws {
        let host = Host(), none = NSRange(location: NSNotFound, length: 0)
        await host.settle()
        await host.type("chào")
        let field = try #require(host.field), kept = host.engine.failedDrafts.saved
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        if marked {
            field.setMarkedText("b", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        } else {
            field.insertText("b", replacementRange: none)
        }
        host.engine.resetDrafts()   // no client here: the send fails, and its text must not come back into this test
        await host.settle()
        #expect(field.string == "b")
        #expect(kept.draft(for: "c1")?.text.contains("chào") != true)
        field.insertText("bạn", replacementRange: marked ? none : NSRange(location: 0, length: 1))
        await host.settle()
        #expect(field.string == "bạn" && kept.draft(for: "c1")?.text == "bạn")
    }

    /// A redraw of the composer in the middle of a composition keeps the word; a text given back meanwhile goes after it.
    @Test(arguments: [false, true]) func aRedrawKeepsTheComposition(givenBack: Bool) async throws {
        let host = Host(), none = NSRange(location: NSNotFound, length: 0)
        await host.settle()
        await host.type("xin ")
        let field = try #require(host.field)
        field.setMarkedText("ch", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        if givenBack {
            host.engine.failedDrafts.stash(ComposerDraft(text: "cũ"), for: "c1", silent: true)
        } else {
            host.engine.resetDrafts()   // any change the pane observes
        }
        await host.settle()
        field.insertText("chào", replacementRange: none)
        await host.settle()
        #expect(field.string == (givenBack ? "xin chào\ncũ" : "xin chào"))
    }

    @Test func draftsSurviveSwitching() async throws {
        let host = Host()
        await host.settle()
        try #require(host.field != nil)
        await host.type("chào An")
        await host.show("c2")
        #expect(host.field?.string == "")
        await host.type("khác")
        await host.show(nil)
        await host.show("c1")
        #expect(host.field?.string == "chào An")
        await host.show("c2")
        #expect(host.field?.string == "khác")
        // Emptied: nothing comes back.
        host.field?.selectAll(nil)
        await host.type("")
        await host.show("c1"); await host.show("c2")
        #expect(host.field?.string == "")
    }

    @Test func mentionsComeBackWithTheirText() async throws {
        let host = Host()
        await host.settle()
        host.engine.failedDrafts.saved.keep(ComposerDraft(text: "chào @An nhé", mentions: [Mention(uid: "7", pos: 5, len: 3)]), for: "c2")
        await host.show("c2")
        #expect(host.field?.string == "chào @An nhé")
        try #require((host.field?.string ?? "").count == 12)
        let token = host.field?.textStorage?.attribute(.zaloMention, at: 6, effectiveRange: nil) as? MentionToken
        #expect(token?.uid == "7")
    }

    @Test func aSentTextDoesNotComeBack() async throws {
        let host = Host()
        await host.settle()
        await host.type("chào")
        host.engine.failedDrafts.stash(ComposerDraft(text: "cũ"), for: "c1", silent: true)   // a failed send returns into the open composer (no alert: the window is off screen)
        await host.settle()
        #expect(host.field?.string == "chào\ncũ")
        await host.show("c2"); await host.show("c1")
        #expect(host.field?.string == "chào\ncũ", "kept once, not appended again")
    }

    @Test func logoutForgetsEverythingAlsoWhatIsStillOnScreen() async throws {
        let host = Host()
        await host.settle()
        await host.type("bí mật")
        await host.show("c2")
        await host.type("đang gõ")
        host.engine.resetDrafts()
        // The pane of the previous account goes away only after the reset: what it holds must not be kept for the next one.
        await host.type(" thêm")
        await host.show(nil)
        await host.show("c1")
        #expect(host.field?.string == "")
        await host.show("c2")
        #expect(host.field?.string == "")
    }

    @Test func blankTextIsNotADraft() {
        let drafts = ConversationDrafts()
        drafts.keep(ComposerDraft(text: "  \n"), for: "c1")
        drafts.keep(ComposerDraft(text: "a"), for: "c2")
        #expect(drafts.draft(for: "c1") == nil && drafts.draft(for: "c2")?.text == "a")
        drafts.keep(ComposerDraft(text: ""), for: "c2")
        #expect(drafts.draft(for: "c2") == nil)
    }
}
