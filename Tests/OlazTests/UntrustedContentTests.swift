import Testing
import AppKit
import SwiftUI
@testable import Olaz

// What content written by other people may cause: bounded text, safe links, no traps. Every fixture is synthetic.

// MARK: - Placeholders (chat-adapter.js)

@Suite struct PlaceholderScriptTests {
    /// One conversation `u2` holding `message` (JS), opened through the real chat-adapter.js; the row Swift receives.
    private func row(_ message: String, setup: String = "", names: String = "{}") -> [String: Any]? {
        let h = ScriptHarness(prelude: """
        var posts = [], names = \(names); \(setup)
        var webkit = { messageHandlers: { zstate: { postMessage: function (s) { posts.push(JSON.parse(JSON.stringify(s))); } }, zlog: { postMessage: function () {} } } };
        var convs = { u2: { messages: [Object.assign({ msgId: '900', cliMsgId: '1', fromUid: 'u2', toUid: 'me1', msgType: 1, status: 1, message: 'tin', sendDttm: 1.7e12 }, \(message))], msgList: {} } };
        window.__zaloStore = { getState: function () { return { user: { userId: 'me1' }, conversations: { alls: convs } }; }, subscribe: function () {}, dispatch: function () {} };
        var loader = { cacheMessageLoader: new Map(), getLastMessagesForConversation: async function () {} };
        var typing = { mapIdTyping: {}, addItemTyping: function () {}, removeItemTyping: function () {} };
        var reactCache = { generateReactMsg: function () {}, updateReactionListener: null, addUpdateReactListener: function () {}, getMessageReactions: async function () { return {}; }, getIconMap: function () { return {}; } };
        var reactSender = { sendQueue: [], sendReaction: function () {} };
        var cfg = { stickerUrl: 'https://s/', sendToMeId: 'cloud1' };
        var chat = { broadCastMessage: function () {}, chatboxController: { convId: 'u2' } };
        var opener = { openConversation: async function () {}, conversationWillOpen: function () {}, closeConversation: async function () {}, sidebar: { getSelectedId: function () { return 'u2'; } } };
        var io = { getFriendManagerModule: async function () { return { default: { getDName: function (u) { return names[u] || ''; }, getAvatar: function () { return ''; } } }; }, getGroupManagerModule: async function () { return { default: {} }; } };
        window.__zaloRequire = { c: {} };
        window.__zaloDI = function () { return [{ instance: chat }, { instance: opener }, { instance: io }]; };
        window.__zaloEachExport = function (req, visit) { [loader, typing, reactCache, reactSender, cfg].forEach(function (ex) { visit(ex, 'x'); }); };
        """)
        h.load("chat-adapter.js")
        h.start("open", "window.__zaloChat.open('u2')")
        h.pump(steps: 12, step: 200)
        #expect(h.failures.isEmpty, "\(h.failures)")
        let json = h.text("JSON.stringify((posts.filter(function (p) { return p.chat; }).pop() || { chat: { messages: [null] } }).chat.messages[0])")
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    /// `msgType` INFO_CHAT: the params are the info message itself.
    private func info(_ template: String, _ highlights: String, setup: String = "") -> String? {
        row("{ msgType: -1909, message: { params: JSON.stringify({ msg: { vi: \(template) }, highLightsV2: \(highlights) }) } }", setup: setup)?["text"] as? String
    }

    @Test func placeholdersAreFilledInOnePass() {
        #expect(info("'%1$s mời %2$s vào'", "[{ type: 1, dpn: 'An' }, { type: 1, dpn: 'Bình' }]") == "An mời Bình vào")
        #expect(info("'%2$s, %1$s, %1$s%9$s'", "[{ type: 1, dpn: 'a' }, { type: 1, dpn: 'b' }]") == "b, a, a")
        // A name that contains a placeholder is text: it is not filled again, and it is not dropped.
        #expect(info("'%1$s và %2$s'", "[{ type: 1, dpn: 'x%2$s' }, { type: 1, dpn: 'Bình' }]") == "x%2$s và Bình")
    }

    @Test func aNestedPayloadStaysSmall() throws {
        // Each name repeats the next placeholder 20 times: filled one after the other this is 20^4 characters (and 20^8 with eight levels).
        let names = "Array.from({ length: 5 }, function (_, i) { return { type: 1, dpn: i < 4 ? Array(21).join('%' + (i + 2) + '$s') : 'x' }; })"
        #expect(try #require(info("'%1$s'", names)).count <= 200)
        // The same through a quote, whose `attach` the sender writes.
        let quoted = row("{ quote: { ownerId: 'u2', cliMsgType: 52, fromD: 'An', attach: JSON.stringify({ params: JSON.stringify({ customMsg: { msg: { vi: '%1$s' }, highLightsV2: \(names) } }) }) } }")
        #expect(try #require((quoted?["quote"] as? [String: Any])?["text"] as? String).hasPrefix("%2$s%2$s"))
    }

    @Test func theResultIsCapped() throws {
        // Many placeholders times a long name, and a long template.
        #expect(try #require(info("Array(50001).join('%1$s')", "[{ type: 1, dpn: Array(1001).join('x') }]")).utf16.count == 4000)
        #expect(try #require(info("Array(100001).join('y')", "[]")).utf16.count == 4000)
    }

    @Test func namesAreNotReplacementPatterns() {
        let card = row("{ msgType: 25, message: { type: '2', title: '' } }", names: "{ u2: \"A$&$'B\" }")?["kind"] as? [String: Any]
        #expect(card?["title"] as? String == "Bạn và A$&$'B đã trở thành bạn")
        let birthday = row("{ msgType: 25, message: { type: '1' } }", names: "{ u2: 'A$&B' }")?["kind"] as? [String: Any]
        #expect(birthday?["title"] as? String == "Hôm nay là sinh nhật của A$&B")
    }
}
