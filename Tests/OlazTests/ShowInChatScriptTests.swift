import Foundation
import Testing
@testable import Olaz

/// "Show in chat" in the real `chat-adapter.js`. The fake loader does what the official one was seen doing (2026-12-01): a jump
/// replaces the list by a window around the message, a newer page is appended, and the newest replace the window again.
@Suite struct ShowInChatScriptTests {
    private func harness(_ extra: String = "") -> ScriptHarness {
        let h = ScriptHarness(prelude: """
        var posts = [], asked = [], subs = [], all = {}, gate = null, lastGate = null;
        var webkit = { messageHandlers: { zstate: { postMessage: function (s) { posts.push(JSON.parse(JSON.stringify(s))); } }, zlog: { postMessage: function () {} } } };
        for (var c of ['u2', 'u3']) { all[c] = []; for (var i = 0; i < 200; i++) all[c].push({ msgId: c + '-' + i, cliMsgId: String(90000 + i), fromUid: i % 2 ? '0' : c, toUid: c, msgType: 1, status: 1, message: 't' + i, sendDttm: 1.69e12 + i * 1000 }); }
        var convs = { u2: { messages: all.u2.slice(-15), msgList: { hasMoreLocal: true } }, u3: { messages: all.u3.slice(-15), msgList: { hasMoreLocal: true } } };
        var put = function (id, messages, extra) { convs[id] = Object.assign({}, convs[id], { messages: messages, msgList: Object.assign({ hasMoreLocal: true }, extra) }); subs.forEach(function (f) { f(); }); };
        var at = function (id, m) { return all[id].findIndex(function (x) { return x.msgId === m; }); };
        var held = async function () { if (gate) await gate; };
        var one = function (id) { return { active: function () {}, deActive: function () {}, get isLastMsgShown() { var l = convs[id].messages; return l.length > 0 && l[l.length - 1].msgId === all[id][all[id].length - 1].msgId; } }; };
        window.__zaloStore = { getState: function () { return { user: { userId: 'me1', displayName: 'Tôi', avatar: '' }, conversations: { alls: convs } }; }, subscribe: function (f) { subs.push(f); }, dispatch: function () {} };
        var loader = {
          cacheMessageLoader: new Map([['u2', one('u2')], ['u3', one('u3')]]),
          getLastMessagesForConversation: async function (id, o) { asked.push('last ' + id + (o && o.forceGetLast ? ' force' : '')); if (failLast) throw 'x'; if (o && o.forceGetLast) { await lastGate; put(id, all[id].slice(-15)); } },
          jumpToMessage: async function (m, id, o) { asked.push('jump ' + m.msgId + ' ' + m.cliMsgId + ' ' + m.fromUid); var i0 = at(id, m.msgId); if (early) put(id, all[id].slice(Math.max(0, i0 - 17), i0 + 19)); await held(); if (fail) throw 'No message found'; if (chat.chatboxController.convId !== id) chat.chatboxController = box(id); var i = at(id, m.msgId); put(id, all[id].slice(Math.max(0, i - 17), i + 19)); return { groupMsgs: convs[id].messages }; },
          loadBottomMessagesForConversation: async function (id) { asked.push('bottom'); await held(); var l = convs[id].messages, i = at(id, l[l.length - 1].msgId), more = all[id].slice(i + 1, i + 51); put(id, l.concat(more)); return more; }
        };
        var fail = false, early = false, failLast = false;
        var box = function (id) { return { convId: id, _loadMoreMessages: async function () { asked.push('top'); await held(); var l = convs[id].messages, i = at(id, l[0].msgId); put(id, all[id].slice(Math.max(0, i - 10), i).concat(l)); return [1]; },
          _loadMoreMessageBottom: function (c) { return loader.loadBottomMessagesForConversation(c); } }; };
        var chat = { broadCastMessage: function () {}, chatboxController: box('u2') };
        var opener = { openConversation: async function (id) { chat.chatboxController = box(id); }, conversationWillOpen: function () {}, closeConversation: async function () { chat.chatboxController = { convId: '' }; }, sidebar: { getSelectedId: function () { return chat.chatboxController.convId; } } };
        var typing = { mapIdTyping: {}, addItemTyping: function () {}, removeItemTyping: function () {} };
        var reactCache = { generateReactMsg: function () {}, updateReactionListener: null, addUpdateReactListener: function () {}, getMessageReactions: async function () { return {}; } };
        var cfg = { stickerUrl: 'https://s/', sendToMeId: 'cloud1' };
        var io = { getFriendManagerModule: async function () { return { default: { getDName: function () { return 'B'; }, getAvatar: function () { return 'https://a/x.jpg'; } } }; }, getGroupManagerModule: async function () { return { default: {} }; } };
        // The official message cache reads the message store; 'u2-9' was deleted.
        var cache = { getMessageAsync: async function (id, conv, cli) { return all[conv].find(function (m) { return (id ? m.msgId === id : m.cliMsgId === cli) && m.msgId !== 'u2-9'; }); }, getMappedMessagesByConvIdAsync: async function () {} };
        window.__zaloRequire = { c: {} };
        window.__zaloDI = function () { return [{ instance: chat }, { instance: opener }, { instance: io }]; };
        window.__zaloEachExport = function (req, visit) { [loader, typing, reactCache, { sendQueue: [], sendReaction: function () {} }, cfg, { default: { messageCache: cache } }].forEach(function (ex) { visit(ex, 'x'); }); };
        window.__zaloMsgActions = { describe: function () { return null; } };
        window.__zaloCardActions = { describe: function () { return null; } };
        \(extra)
        var chats = function () { return posts.filter(function (p) { return p.chat; }).map(function (p) { return p.chat; }); };
        var ids = function () { var l = []; chats().forEach(function (c) { if (c.reset) l = []; l = l.filter(function (x) { return c.removed.indexOf(x) < 0; }); c.messages.forEach(function (m) { if (l.indexOf(m.id) < 0) l.push(m.id); }); }); return l; };
        var away = function () { return chats().reduce(function (a, c) { return c.away === undefined ? a : c.away; }, undefined); };
        """)
        h.load("chat-adapter.js")
        _ = h.runUntilSettled("open", "window.__zaloChat.open('u2')", step: 200)
        h.pump(steps: 3, step: 200)
        h.ctx.evaluateScript("asked = []")
        #expect(h.failures.isEmpty, "\(h.failures)")
        return h
    }

    /// The first draw of a chat waits a moment for its reactions (a local read), so reacted rows don't grow right after it.
    @Test func theFirstDrawWaitsForReactions() {
        let h = harness("var answered = -1; reactCache.getMessageReactions = function () { return new Promise(function (r) { setTimeout(function () { answered = posts.filter(function (p) { return p.chat; }).length; r({}); }, 200); }); };")
        #expect(h.number("answered") == 0 && h.text("String(chats()[0].reset)") == "true")
    }

    private func jump(_ h: ScriptHarness, _ id: String, _ conv: String = "u2") -> [String: Any]? { h.run("jump", "window.__zaloChat.jump('\(conv)', '\(id)')") }

    @Test func aMessageThatIsNotLoaded() {
        let h = harness()
        #expect(h.text("String(away())") == "false")
        let shown = jump(h, "u2-50")
        #expect(shown?["state"] as? String == "shown" && shown?["id"] as? String == "u2-50", "\(String(describing: shown))")
        #expect(h.text("JSON.stringify(asked)") == #"["jump u2-50 90050 u2"]"#)
        #expect(h.text("String(away())") == "true")
        #expect(h.number("ids().length") == 36 && h.text("String(chats()[chats().length - 1].reset)") == "true", "the window replaces the list")
    }

    /// Rows of my own messages carry the client's id.
    @Test func myOwnMessage() {
        let h = harness()
        #expect(jump(h, "90051")?["id"] as? String == "90051")
        #expect(h.text("JSON.stringify(asked)") == #"["jump u2-51 90051 0"]"#)
    }

    @Test func aLoadedMessageLoadsNothing() {
        let h = harness()
        #expect(jump(h, "u2-190")?["id"] as? String == "u2-190")
        #expect(h.number("asked.length") == 0 && h.text("String(away())") == "false")
    }

    /// Never asked for: the official client would ask the server for a message it does not know.
    @Test func aMessageThatIsGone() {
        let h = harness()
        for id in ["u2-9", "u2-999", "u3-50"] { #expect(jump(h, id)?["state"] as? String == "gone", "\(id)") }
        #expect(h.number("asked.length") == 0)
        h.ctx.evaluateScript("fail = true")
        #expect(jump(h, "u2-50")?["state"] as? String == "failed")
        #expect(h.text("String(away())") == "false" && h.number("ids().length") == 15, "the chat stays where it was")
    }

    /// Another message than the one asked for is not it.
    @Test func aWrongAnswerOfTheStore() {
        let h = harness()
        h.ctx.evaluateScript("cache.getMessageAsync = async function () { return all.u2[40]; };")
        #expect(jump(h, "u2-50")?["state"] as? String == "gone" && h.number("asked.length") == 0)
    }

    @Test func aChatThatIsNotOpen() {
        let h = harness()
        #expect(jump(h, "u3-50", "u3")?["state"] as? String == "not-open")
        #expect(h.number("asked.length") == 0)
    }

    @Test func newerPagesUntilTheNewest() {
        let h = harness()
        _ = jump(h, "u2-50")
        for (n, away) in [(86, "true"), (136, "true"), (167, "false")] {
            #expect(h.run("newer", "window.__zaloChat.newer('u2').then(function (n) { return { n: n }; })")?["n"] as? String == "grew")
            #expect(h.number("ids().length") == n)
            #expect(h.text("String(away())") == away)
        }
        #expect(h.run("newer", "window.__zaloChat.newer('u2').then(function (n) { return { n: n }; })")?["n"] as? String == "none", "there is nothing newer")
        #expect(h.text("JSON.stringify(asked.filter(function (x) { return x === 'bottom'; }))") == #"["bottom","bottom","bottom"]"#)
    }

    @Test func backToTheNewest() {
        let h = harness()
        _ = jump(h, "u2-50")
        _ = h.run("newest", "window.__zaloChat.newest('u2').then(function () { return {}; })")
        #expect(h.text("String(asked[1])") == "last u2 force")
        #expect(h.text("String(away())") == "false" && h.number("ids().length") == 15 && h.text("ids()[14]") == "90199")
    }

    /// Two loads at once would leave two ranges in one list with nothing between them.
    @Test func oneLoadAtATime() {
        for first in ["loadMore", "newer"] {
            let h = harness()
            _ = jump(h, "u2-50")
            h.ctx.evaluateScript("asked = []; var open; gate = new Promise(function (r) { open = r; }); window.__zaloChat.\(first)('u2');")
            h.pump(steps: 3, step: 100)
            h.ctx.evaluateScript("var done = false; window.__zaloChat.newest('u2').then(function () { done = true; });")
            h.pump(steps: 3, step: 100)
            #expect(h.number("asked.length") == 1, "\(first) is still loading")
            h.ctx.evaluateScript("open(); gate = null;")
            h.pump(steps: 12, step: 100)
            #expect(h.text("String(done)") == "true" && h.number("ids().length") == 15 && h.text("String(away())") == "false", "\(first)")
        }
    }

    /// A load that never ends does not let the next one in; the user is told.
    @Test func aLoadThatHangs() {
        let h = harness()
        h.ctx.evaluateScript("gate = new Promise(function () {}); window.__zaloChat.loadMore('u2');")
        h.pump(steps: 2, step: 100)
        #expect(jump(h, "u2-50")?["state"] as? String == "busy")
    }

    /// A chat left in the past is opened at its newest messages again.
    @Test func openingItAgainShowsTheNewest() {
        for via in ["", "u3"] {
            let h = harness()
            _ = jump(h, "u2-50")
            h.ctx.evaluateScript("asked = []")
            if !via.isEmpty { _ = h.runUntilSettled("other", "window.__zaloChat.open('\(via)')", step: 200) }
            _ = h.runUntilSettled("again", "window.__zaloChat.open('u2')", step: 200)
            h.pump(steps: 3, step: 200)
            #expect(h.text("String(asked.indexOf('last u2 force') >= 0)") == "true")
            #expect(h.text("String(away())") == "false")
            #expect(h.number("ids().length") == 15)
        }
        // Without a jump nothing is forced.
        let h = harness()
        _ = h.runUntilSettled("again", "window.__zaloChat.open('u2')", step: 200)
        #expect(h.text("JSON.stringify(asked)") == #"["last u2"]"#)
    }

    /// The reader chose another chat, or the chat was locked, before the window arrived. The official jump opens the chat it is
    /// for; that must not bring back one that was left.
    @Test(arguments: ["u3", ""]) func aChatThatWasLeftIsNotShown(other: String) {
        let h = harness()
        h.ctx.evaluateScript("var open; gate = new Promise(function (r) { open = r; });")
        h.start("jump", "window.__zaloChat.jump('u2', 'u2-50')")
        h.pump(steps: 3, step: 100)
        _ = h.runUntilSettled("other", other.isEmpty ? "window.__zaloChat.close('u2')" : "window.__zaloChat.open('\(other)')", step: 200)
        h.ctx.evaluateScript("posts = []; open(); gate = null;")
        h.pump(steps: 10, step: 200)
        #expect(h.result("jump")?["state"] as? String == "not-open")
        #expect(h.text("String(chats().some(function (c) { return c.convId === 'u2'; }))") == "false")
        #expect(h.text("String(chat.chatboxController.convId)") == other, "the official client is where the reader is")
    }

    // MARK: What the review found

    /// A page of the window that lands after the chat was opened again would stand next to the newest with nothing between.
    @Test(arguments: ["loadMore", "newer"]) func openingAgainWaitsForAPage(first: String) {
        let h = harness()
        _ = jump(h, "u2-50")
        h.ctx.evaluateScript("var open; gate = new Promise(function (r) { open = r; }); window.__zaloChat.\(first)('u2');")
        h.pump(steps: 2, step: 100)
        _ = h.runUntilSettled("other", "window.__zaloChat.open('u3')", step: 200)
        h.start("again", "window.__zaloChat.open('u2')")
        h.pump(steps: 4, step: 100)
        h.ctx.evaluateScript("open(); gate = null;")
        h.pump(steps: 12, step: 100)
        #expect(h.number("ids().length") == 15 && h.text("ids()[0]") == "90185" && h.text("String(away())") == "false", "\(h.text("ids().join()"))")
    }

    /// Whatever the jump came to: a list that was replaced is known to be.
    @Test func aJumpThatFailsAfterReplacingTheList() {
        let h = harness()
        h.ctx.evaluateScript("early = true; fail = true")
        #expect(jump(h, "u2-50")?["state"] as? String == "failed")
        h.pump(steps: 4, step: 100)
        #expect(h.text("String(away())") == "true" && h.number("ids().length") == 36)
    }

    @Test func anOpeningThatFailsKeepsTheChatAway() {
        let h = harness()
        _ = jump(h, "u2-50")
        h.ctx.evaluateScript("failLast = true")
        _ = h.runUntilSettled("again", "window.__zaloChat.open('u2')", step: 200)
        h.pump(steps: 3, step: 200)
        #expect(h.text("String(away())") == "true")
        h.ctx.evaluateScript("failLast = false")
        _ = h.runUntilSettled("again", "window.__zaloChat.open('u2')", step: 200)
        h.pump(steps: 3, step: 200)
        #expect(h.text("String(away())") == "false" && h.number("ids().length") == 15)
    }

    /// The list is replaced before the jump is over: until then nothing is posted, or the window would pass for the newest messages.
    @Test func aWindowIsNeverPostedAsTheNewest() {
        let h = harness()
        h.ctx.evaluateScript("early = true; var open; gate = new Promise(function (r) { open = r; }); posts = [];")
        h.start("jump", "window.__zaloChat.jump('u2', 'u2-50')")
        h.pump(steps: 6, step: 100)
        #expect(h.number("chats().length") == 0)
        h.ctx.evaluateScript("open()")
        h.pump(steps: 6, step: 100)
        #expect(h.number("chats().length") > 0 && h.text("String(chats().every(function (c) { return c.away; }))") == "true")
        // The same the other way: opening it again, the window is not posted before the newest are there.
        h.ctx.evaluateScript("gate = null; lastGate = new Promise(function (r) { open = r; }); posts = [];")
        h.start("again", "window.__zaloChat.open('u2')")
        h.pump(steps: 6, step: 100)
        #expect(h.number("chats().length") == 0)
        h.ctx.evaluateScript("open(); lastGate = null;")
        h.pump(steps: 6, step: 100)
        #expect(h.number("ids().length") == 15 && h.text("String(chats().some(function (c) { return c.away; }))") == "false")
    }

    /// Something sent while away (a sticker, a file): the official list is what was sent, and asks to be loaded again.
    @Test func sendingWhileAwayLoadsTheNewest() {
        let h = harness()
        _ = jump(h, "u2-50")
        h.ctx.evaluateScript("""
        asked = []; var sent = { msgId: '777', cliMsgId: '778', fromUid: '0', toUid: 'u2', msgType: 1, status: 1, message: 'x', sendDttm: 1.69e12 + 999000 };
        all.u2.push(sent); convs.u2.needReloadMessage = true; put('u2', [sent]);
        """)
        h.pump(steps: 8, step: 100)
        #expect(h.text("JSON.stringify(asked)") == #"["last u2 force"]"#)
    }

    /// Without a jump that is the official client's business.
    @Test func sendingAtTheNewestLoadsNothing() {
        let h = harness()
        h.ctx.evaluateScript("convs.u2.needReloadMessage = true; put('u2', all.u2.slice(-16));")
        h.pump(steps: 8, step: 100)
        #expect(h.number("asked.length") == 0)
    }

    /// A load that never ends does not block the chat for good.
    @Test func aLoadThatHangsIsGivenUp() {
        let h = harness()
        h.ctx.evaluateScript("gate = new Promise(function () {}); window.__zaloChat.loadMore('u2');")
        h.pump(steps: 2, step: 100)
        h.ctx.evaluateScript("gate = null; asked = [];")
        #expect(h.run("newer", "window.__zaloChat.newer('u2').then(function (n) { return { n: n }; })", steps: 80, step: 100)?["n"] as? String == "busy")
        h.pump(steps: 1, step: 30_000)
        h.start("more", "window.__zaloChat.loadMore('u2')").pump(steps: 5, step: 100)
        #expect(h.text("JSON.stringify(asked)") == #"["top"]"#)
    }

    /// From another chat: the request can come before the chat is being opened.
    @Test func aJumpWaitsForTheChatToOpen() {
        let h = harness()
        h.start("jump", "window.__zaloChat.jump('u3', 'u3-50')")
        h.pump(steps: 3, step: 100)
        h.start("other", "window.__zaloChat.open('u3')").pump(steps: 30, step: 100)
        #expect(h.result("jump")?["id"] as? String == "u3-50", "\(String(describing: h.result("jump")))")
    }

    /// The first photo of an album can carry the album's own id; its row then has "#0".
    @Test func theFirstPhotoOfAnAlbum() {
        let h = harness()
        h.ctx.evaluateScript("""
        var photo = function (id) { return { msgId: id, cliMsgId: 'c' + id, message: { hdUrl: 'https://cdn.example.test/' + id } }; };
        all.u2[60] = Object.assign({}, all.u2[60], { msgType: 2503, message: [photo('u2-60'), photo('p2')] });
        """)
        h.ctx.evaluateScript("put('u2', all.u2.slice(50, 70)); posts = [];")
        h.pump(steps: 3, step: 100)
        #expect(h.text("String(ids().indexOf('u2-60#0') >= 0)") == "true", "the fixture: \(h.text("ids().join()"))")
        #expect(jump(h, "u2-60")?["id"] as? String == "u2-60#0")
        #expect(h.number("asked.length") == 0, "it is on screen")
    }

    /// After returning to the newest, the message a reply quotes is not loaded any more. It is quoted all the same.
    @Test func aReplyKeepsItsQuote() {
        let h = harness()
        h.ctx.evaluateScript("""
        var quoted = [], cc = chat.chatboxController; cc._getConversationInfo = function () { return {}; }; cc._quoteBannerData = { _clear: function () {} };
        cc._replyMessage = async function (m) { quoted.push(m.msgId); }; cc._processSendMessage = async function (t, text, l, q) { quoted.push(q); };
        """)
        _ = h.run("send", "window.__zaloChat.sendText('u2', 'x', 'u2-50', []).then(function (s) { return { s: s }; })", steps: 20, step: 100)
        #expect(h.text("JSON.stringify(quoted)") == #"["u2-50",true]"#)
    }

    /// A jump that never ends must not keep the chat from showing what comes in.
    @Test(arguments: [false, true]) func aJumpThatHangs(early: Bool) {
        let h = harness()
        h.ctx.evaluateScript("early = \(early); gate = new Promise(function () {}); posts = [];")
        h.start("jump", "window.__zaloChat.jump('u2', 'u2-50')")
        h.pump(steps: 20, step: 1000)
        #expect(h.number("chats().length") == 0)
        h.pump(steps: 14, step: 1000)
        #expect(h.text("String(away())") == "\(early)" && h.number("ids().length") == (early ? 36 : 15))
        if !early {
            h.ctx.evaluateScript("all.u2.push(Object.assign({}, all.u2[0], { msgId: 'new' })); put('u2', all.u2.slice(-16));")
            h.pump(steps: 3, step: 200)
            #expect(h.text("String(ids().indexOf('new') >= 0)") == "true")
        }
    }
}
