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

// MARK: - Links

@Suite struct MessageLinkTests {
    private func links(_ text: AttributedString) -> [String] { text.runs.compactMap { $0.link?.absoluteString } }

    @Test(arguments: ["smb://evil.example/share", "afp://evil.example/x", "nfs://evil.example/x", "cifs://evil.example/x", "ftp://evil.example/x",
                      "file:///System/Applications/Calculator.app", "file://evil.example/share/x.app", "ssh://evil.example", "vnc://evil.example",
                      "telnet://evil.example", "shortcuts://run-shortcut?name=x", "itms-services://?action=x", "vscode://a/b", "zoommtg://x.example/join",
                      "facetime://123", "x-apple.systempreferences:com.apple.preference", "javascript:alert(1)", "zalomention:999", "SMB://evil.example/share"])
    func otherSchemesStayTextAndOpenNothing(_ raw: String) throws {
        #expect(links(ChatFormat.linkified("xem \(raw) nhé", mine: false)) == [])
        #expect(links(ChatFormat.mentioned("@An \(raw)", mentions: [Mention(uid: "7", pos: 0, len: 3)], mine: false, myId: nil)) == ["zalomention:7"])
        if let url = URL(string: raw), url.scheme != ChatFormat.mentionScheme { #expect(ChatFormat.linkAction(url) == .ignore) }
    }

    @Test(arguments: ["https://ok.example/a?b=1", "http://ok.example", "mailto:an@ok.example", "tel:0901234567"])
    func plainLinksStayClickable(_ raw: String) throws {
        #expect(links(ChatFormat.linkified("xem \(raw) nhé", mine: false)) == [raw])
        #expect(ChatFormat.linkAction(try #require(URL(string: raw))) == .open)
    }

    @Test func bareDomainsAndMentions() throws {
        // The system picks the scheme: http before macOS 27.3, https since.
        let bare = links(ChatFormat.linkified("xem www.ok.example nhé", mine: true))
        #expect(bare == ["https://www.ok.example"] || bare == ["http://www.ok.example"])
        #expect(ChatFormat.linkAction(try #require(URL(string: "zalomention:g12"))) == .mention("g12"))
        #expect(ChatFormat.linkAction(try #require(URL(string: "zalomention:"))) == .ignore)
        // A web link without a host is not one.
        #expect(ChatFormat.linkAction(try #require(URL(string: "https:///x"))) == .ignore)
    }

    /// Names, captions and titles reach `Text` inside interpolations: they must not be read as Markdown (which would make links).
    @Test func interpolatedContentIsNotMarkdown() {
        let name = "[bấm](smb://evil.example/x)"
        #expect(Text("Trả lời \(name)")._resolveText(in: EnvironmentValues()) == "Trả lời " + name)
    }

    /// Received files are judged by what they are, not only by their name.
    @Test func filesThatMayRunAreNotOpened() throws {
        let dir = TestTemp.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("a.txt"), program = dir.appendingPathComponent("b"), alias = dir.appendingPathComponent("c.txt")
        try Data("x".utf8).write(to: plain)
        try Data("x".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: program)
        #expect(ShellOpenPolicy.mayOpenReceived(plain, displayName: "báo cáo.txt"))
        #expect(!ShellOpenPolicy.mayOpenReceived(plain, displayName: "a.command"))
        #expect(!ShellOpenPolicy.mayOpenReceived(program, displayName: "ảnh"))
        #expect(!ShellOpenPolicy.mayOpenReceived(alias, displayName: "c.txt"))
    }
}

// MARK: - Numbers and dates

@Suite struct HostileNumberTests {
    private let huge = NSNumber(value: 1e300)

    @Test func reactionTotalsAreClamped() throws {
        let users: [[String: Any]] = (0..<2000).map { ["uid": "\($0)", "total": huge, "icons": [["emoji": "👍", "count": huge]]] }
        let detail = try #require(ReactionDetail(json: ["tabs": [["emoji": "👍", "total": huge]], "users": users]))
        #expect(detail.total == clampedInt(1e300) && detail.tabs[0].total == detail.total)
        #expect(detail.rows(for: "👍").count == 2000)
        #expect(ReactionDetail.shortCount(detail.total) == "9k+")
        let negative = try #require(ReactionDetail(json: ["users": [["uid": "1", "total": -5]]]))
        #expect(negative.total == 0)
    }

    @Test func pollTotalsAreClamped() throws {
        let options: [[String: Any]] = (0..<2000).map { ["id": "\($0)", "content": "x", "votes": huge] }
        let poll = try #require(PollDetail(json: ["id": "1", "options": options]))
        #expect(poll.totalVotes == clampedInt(1e300))
    }

    @MainActor @Test func cloudSizesAreClamped() {
        let size = clampedInt64(1e300)
        #expect(CloudBreakdown(photo: size, video: size, file: size, voice: size).total == size)
        #expect(CloudBreakdown(photo: .max, video: .max, file: 0, voice: 0).total == size)
        #expect(clampedSum((0..<3000).lazy.map { _ in Int64.max }) == size)
        #expect(clampedSum([1, 2, 3]) == 6)
        #expect(CloudFormat.duration(65) == "1:05" && CloudFormat.duration(.nan) == "0:00" && !CloudFormat.duration(1e300).isEmpty)
        #expect(VideoPlayback.timeString(65) == "1:05" && !VideoPlayback.timeString(1e300).isEmpty)
    }

    @Test(arguments: [1e300, -1e300, 9e15, 0, 1.7e12]) func datesAreClamped(_ ms: Double) {
        let message = ChatMessage(json: ["id": "1", "date": NSNumber(value: ms), "kind": ["type": "text"]], fallbackConversation: "c")!
        #expect(abs(message.date.timeIntervalSince1970) <= 9e12)
        #expect(!ChatFormat.daySeparator(message.date).isEmpty)
        #expect(contentDate(ms) == (ms == 1.7e12 ? Date(timeIntervalSince1970: 1.7e9) : nil))
    }
}

// MARK: - Editing at a mention

@MainActor @Suite struct MentionEditingTests {
    private struct Field {
        let view: ComposerTextView.FieldTextView
        let coordinator: ComposerTextView.Coordinator
    }

    private func field(_ text: String, _ mentions: [Mention]) -> Field {
        let view = ComposerTextView.FieldTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        let coordinator = ComposerTextView.Coordinator(
            ComposerTextView(text: .constant(text), mentions: .constant(mentions), height: .constant(20), focusTick: 0, onSend: {}))
        view.delegate = coordinator
        view.allowsUndo = true
        ComposerTextView.setContent(view, text: text, mentions: mentions)
        return Field(view: view, coordinator: coordinator)
    }

    @Test func deleteBesideAMentionRemovesIt() {
        let f = field("chào @An Bình nhé", [Mention(uid: "1", pos: 5, len: 8)])
        f.view.setSelectedRange(NSRange(location: 13, length: 0))
        f.view.deleteBackward(nil)
        #expect(f.view.string == "chào  nhé" && f.view.selectedRange().location == 5)
        f.view.deleteBackward(nil)   // the next one is an ordinary delete again
        #expect(f.view.string == "chào nhé")
    }

    @Test func replacingInsideAMentionReplacesAllOfIt() {
        let f = field("@An Bình nhé", [Mention(uid: "1", pos: 0, len: 8)])
        f.view.setSelectedRange(NSRange(location: 3, length: 2))
        f.view.insertText("x", replacementRange: f.view.selectedRange())
        #expect(f.view.string == "x nhé")
    }

    /// The send button during a composition: nothing of it, or of a text waiting for its end, comes back.
    @Test func clearingEndsAComposition() {
        let f = field("chào ", [])
        let handle = ComposerHandle(), none = NSRange(location: NSNotFound, length: 0)
        handle.textView = f.view
        f.view.setMarkedText("An", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        f.coordinator.deferExternal(base: f.view.string, text: "cũ", mentions: [])
        handle.clear()
        #expect(f.view.string == "" && !f.view.hasMarkedText())
        f.view.insertText("b", replacementRange: none)
        #expect(f.view.string == "b")
    }

    @Test func clearingClosesTheMentionList() {
        let f = field("", [])
        var query: MentionQuery?
        f.coordinator.parent.mentionsEnabled = true
        f.coordinator.parent.onMentionQuery = { query = $0 }
        let handle = ComposerHandle()
        handle.textView = f.view
        f.view.insertText("@A", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(query?.text == "A")
        handle.clear()
        #expect(query == nil)
    }

    @Test func aRangeOverTwoMentionsRemovesBoth() {
        let f = field("@An@Binh z", [Mention(uid: "1", pos: 0, len: 3), Mention(uid: "2", pos: 3, len: 5)])
        f.view.setSelectedRange(NSRange(location: 2, length: 3))
        f.view.deleteBackward(nil)
        #expect(f.view.string == " z")
    }
}

// MARK: - Screenshots

@MainActor @Suite struct ScreenshotPasteboardTests {
    private func png(_ color: NSColor) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.setColor(color, atX: 0, y: 0)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func onlyWhatTheCaptureWroteIsSent() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = try png(.red), shot = try png(.blue)
        board.clearContents()
        board.setData(before, forType: .png)
        let capture = ScreenCapture(executable: URL(fileURLWithPath: "/usr/bin/false"), pasteboard: board)
        capture.begin(in: "c1")
        #expect(capture.shot() == nil, "the picture that was there before is not the screenshot")
        board.clearContents()
        board.setData(shot, forType: .png)
        #expect(capture.shot() == shot)
        // The next capture starts over: the last shot is an old picture to it.
        capture.begin(in: "c1")
        #expect(capture.shot() == nil)
    }

    /// An answer that comes when no capture runs (late, or a second one) sends nothing, whatever was copied since.
    @Test func answersOutsideACaptureAreIgnored() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let capture = ScreenCapture(executable: URL(fileURLWithPath: "/usr/bin/false"), pasteboard: board)
        board.clearContents()
        board.setData(try png(.red), forType: .png)
        var outcomes = 0
        capture.onOutcome = { _ in outcomes += 1 }
        for command in ["cap:acceptScrs", "cap:send2meScrs", "cap:forwardScrs"] {
            capture.handle(ScreenCapture.Frame(id: 1, command: command, data: "/etc/hosts"))
        }
        #expect(outcomes == 0)
    }

    /// The whole answer path: "Gửi" from a tool that wrote nothing sends nothing and says so.
    @Test func anEmptyCaptureSendsNothing() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(try png(.red), forType: .png)
        let capture = ScreenCapture(executable: URL(fileURLWithPath: "/usr/bin/false"), pasteboard: board)
        for command in ["cap:acceptScrs", "cap:send2meScrs", "cap:forwardScrs"] {
            var outcomes: [ScreenCapture.Outcome] = []
            capture.onOutcome = { outcomes.append($0) }
            capture.begin(in: "c1")
            capture.handle(ScreenCapture.Frame(id: 1, command: command, data: nil))
            #expect(outcomes.count == 1)
            guard case .failed(_, "c1")? = outcomes.first else { Issue.record("\(command) sent the old picture"); continue }
        }
    }
}

// MARK: - The newest row and the tour

@Suite(.serialized) @MainActor struct MessageTourAnchorTests {
    /// Outside the tour the newest row carries no anchor: its appear / disappear hooks fed an endless layout loop when an album arrived.
    @Test func theNewestRowIsAnAnchorOnlyDuringItsStep() async {
        let registry = TourAnchorRegistry(), shell = ShellModel()
        let message = ChatMessage(id: "1", conversationId: "c1", senderId: "u", senderName: "An", senderAvatar: nil, isMine: false, kind: .text, text: "x",
                                  date: Date(timeIntervalSince1970: 1.7e9), status: .sent, quote: nil, reactions: [], isE2EE: false)
        // Another instance owns the step, so no popover opens in the off-screen window.
        let owner = UUID()
        registry.register(.message, id: owner)
        let host = NSHostingView(rootView: MessageRow(message: message, isGroup: false, firstInGroup: true, lastInGroup: true, showStatus: false, isNewest: true,
                                                      onReply: { _ in }, onReact: { _, _ in })
            .environment(ZaloEngine()).environment(shell).environment(\.tourAnchors, registry))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        func anchored() async -> Bool {
            for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(15)) }
            return registry.count(of: .message) > 1
        }
        #expect(await !anchored())
        shell.tour = .search
        #expect(await !anchored())
        shell.tour = .message
        #expect(await anchored())
        shell.tour = nil
        #expect(await !anchored())
    }
}
