import AppKit
import SwiftUI
import Testing
@testable import Olaz

@Suite @MainActor struct ChatHistoryRuleTests {
    private func message(_ n: Int) -> ChatMessage { Fixture.message(n) }

    @Test func theBandIsWideOnlyAwayFromTheNewestMessages() {
        #expect(ChatHistory.wantsOlder(top: 6300, visible: 800, fromBottom: 5000))
        #expect(!ChatHistory.wantsOlder(top: 6500, visible: 800, fromBottom: 5000))
        #expect(!ChatHistory.wantsOlder(top: 2300, visible: 800, fromBottom: 100), "a chat that was only opened")
        #expect(ChatHistory.wantsOlder(top: 100, visible: 800, fromBottom: 100), "a history too short to scroll")
        #expect(ChatHistory.wantsOlder(top: 100, visible: 20, fromBottom: 5000), "never narrower than the pull distance")
    }

    @Test func olderMessagesStayOutWhileAPageIsHeld() {
        let all = (1...5).map(message)
        #expect(ChatHistory.shown(all, from: "m3").map(\.id) == ["m3", "m4", "m5"])
        #expect(ChatHistory.shown(all, from: nil) == all)
        #expect(ChatHistory.shown(all, from: "deleted") == all, "never hides everything")
    }

    @Test func aHeldPageIsShownAtAPauseOrAtTheTop() {
        #expect(ChatHistory.mayShow(moving: false, atTop: false))
        #expect(ChatHistory.mayShow(moving: true, atTop: true))
        #expect(!ChatHistory.mayShow(moving: true, atTop: false))
    }

    @Test func theAnchorPutsTheRowBackWhereItWas() {
        // scrollTo(id, anchor: a) puts the row's point a on the view's point a: minY = a · (visible − height).
        let a = ChatHistory.anchor(y: 150, height: 100, visible: 700)
        #expect(a.map { abs($0.y * 600 - 150) < 0.001 } == true)
        #expect(ChatHistory.anchor(y: 10, height: 700, visible: 700) == nil, "a row as tall as the view has no such point")
    }

    @Test func aRowThatLeftTheScreenIsNotAPlace() {
        let frames = RowFrames()
        frames.moved(top: 0, content: 2000, visible: 500, fromBottom: 1500)
        frames.set("gone", CGRect(x: 0, y: 10, width: 100, height: 40))   // still says it is at the top
        frames.set("a", CGRect(x: 0, y: 50, width: 100, height: 40))
        frames.set("b", CGRect(x: 0, y: 90, width: 100, height: 40))
        frames.ids = ["a", "b"]
        #expect(frames.place(in: ["gone", "a", "b"])?.id == "a")
        #expect(frames.place(in: ["gone", "b"])?.id == "b", "only rows that are in the list")
        #expect(frames.place(in: ["gone"]) == nil)
    }

    @Test func requestsNeedRoomAndOneAtATime() {
        func may(_ inBand: Bool = true, more: Bool = true, loading: Bool = false, held: Int = 0, count: Int = 5, unattended: Int = 0) -> Bool {
            ChatHistory.mayRequest(inBand: inBand, hasMore: more, loading: loading, held: held, count: count, unattended: unattended)
        }
        #expect(may())
        #expect(!may(false) && !may(more: false) && !may(loading: true) && !may(count: 0))
        #expect(may(held: 4) && !may(held: 5), "pages that wait are limited")
        #expect(may(unattended: 4) && !may(unattended: 5))
    }
}

private enum Fixture {
    @MainActor static func message(_ n: Int) -> ChatMessage {
        let text = String(repeating: "dòng chữ số \(n) ", count: 1 + abs(n &* 7919) % 23)
        return ChatMessage(json: ["id": "m\(n)", "convId": "c1", "senderId": n % 3 == 0 ? "a" : "b", "kind": ["type": "text"], "text": text,
                                  "date": Double(1_700_000_000_000 + n * 400_000)], fallbackConversation: "c1")!
    }
}

/// The real message list in an off-screen window, between the bars the chat has above and below it.
@Suite(.serialized) @MainActor struct ChatHistoryListTests {
    @MainActor private final class Host {
        let engine = ZaloEngine(), frames = RowFrames(), window: NSWindow
        var requests = 0
        private var lowest: Int
        init(count: Int = 50) {
            lowest = -count
            window = NSWindow(contentRect: NSRect(x: -9000, y: 0, width: 600, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            engine.messages["c1"] = (-count..<0).map(Fixture.message)
            engine.hasMoreHistory["c1"] = true
            let list = MessageList(conversation: .init(id: "c1", isGroup: true, name: "c1", avatar: nil, pinned: false, members: 2, unread: 0, preview: nil),
                                   scrollToBottomTick: 0, jumpTarget: .constant(nil), onReply: { _ in },
                                   frames: frames, requestOlder: { [unowned self] _ in requests += 1 })
                .safeAreaBar(edge: .top, spacing: 0) { Color.red.frame(height: 44) }
                .safeAreaBar(edge: .bottom, spacing: 0) { Color.green.frame(height: 90) }
                .frame(width: 600, height: 700)
            window.contentView = NSHostingView(rootView: list.environment(engine).environment(ShellModel()))
            window.orderFrontRegardless()
        }
        func settle(_ ms: Int = 500) async {
            for _ in 0..<(ms / 20) { window.contentView?.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
        }
        var scroll: NSScrollView? {
            func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }
        /// Up by `points`, in steps, as a finger would.
        func up(_ points: CGFloat) async {
            for _ in 0..<Int(points / 60) {
                guard let scroll else { return }
                let top = -scroll.contentView.contentInsets.top
                scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: max(top, scroll.contentView.bounds.origin.y - 60)))
                scroll.reflectScrolledClipView(scroll.contentView)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        func land(_ count: Int = 15) {
            engine.messages["c1"] = (lowest - count..<lowest).map(Fixture.message) + (engine.messages["c1"] ?? [])
            lowest -= count
        }
        var onScreen: [String: CGFloat] { frames.onScreen.mapValues(\.minY) }
    }

    @Test func openingAChatRequestsNothing() async {
        let host = Host()
        await host.settle(1200)
        #expect(host.frames.top > 2000 && host.frames.content - host.frames.top - host.frames.visible < 60, "shows the newest messages")
        #expect(host.requests == 0)
    }

    @Test func scrollingBackRequestsAheadOnePageAtATime() async throws {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        #expect(host.frames.top > 200, "still far from the top")
        #expect(host.requests == 1)
        await host.settle(400)
        #expect(host.requests == 1, "nothing landed yet")
    }

    @Test func aPageThatLandsMovesNothing() async throws {
        for count in [15, 50] {
            let host = Host()
            await host.settle(800)
            await host.up(1800)
            await host.settle(200)
            let before = host.onScreen
            try #require(before.count > 1)
            let content = host.frames.content
            host.land(count)
            await host.settle(600)
            #expect(host.frames.content > content + 300, "the page is in the list")
            let now = host.onScreen
            let shifts = before.compactMap { id, y in now[id].map { abs($0 - y) } }
            #expect(shifts.count == before.count && (shifts.max() ?? 999) < 2, "page of \(count): \(shifts)")
        }
    }

    @Test func pagesStopWhenNobodyScrolls() async {
        let host = Host(count: 30)
        await host.settle(800)
        await host.up(600)
        for _ in 0..<12 { let asked = host.requests; await host.settle(200); if host.requests > asked || host.requests > 0 { host.land(1) } }
        await host.settle(300)
        #expect(host.requests >= 2 && host.requests <= 6, "\(host.requests)")
    }

    @Test func aShortHistoryFillsTheView() async {
        let host = Host(count: 2)
        await host.settle(800)
        #expect(host.requests == 1)
        host.land(2)
        await host.settle(800)
        #expect(host.requests == 2)
    }

    @Test func aPageWaitsWhileTheViewMoves() async throws {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        try #require(host.requests == 1)
        let scroll = try #require(host.scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        await host.settle(100)
        let content = host.frames.content
        host.land(50)
        await host.settle(300)
        #expect(abs(host.frames.content - content) < 300, "not in the list yet")
        // A new message at the other end does not wait for the page.
        let waiting = host.frames.content
        host.engine.messages["c1"]?.append(Fixture.message(5))
        await host.settle(300)
        #expect(host.frames.content > waiting + 20 && host.frames.content < waiting + 600, "only the new message was added")
        #expect(host.requests == 1)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await host.settle(400)
        #expect(host.frames.content > content + 1500, "shown once the view rests")
    }

    /// A long flick: pages keep coming while the first ones wait, up to the limit, and all are shown at the pause.
    @Test func pagesPileUpWhileTheViewMoves() async throws {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        let scroll = try #require(host.scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        await host.settle(100)
        let content = host.frames.content
        for _ in 0..<9 { let asked = host.requests; host.land(4); await host.settle(160); if host.requests == asked { break } }
        #expect(host.requests == 5, "\(host.requests)")
        #expect(abs(host.frames.content - content) < 300)
        let before = host.onScreen
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await host.settle(500)
        let now = host.onScreen
        #expect(host.frames.content > content + 1000)
        #expect(before.allSatisfy { id, y in now[id].map { abs($0 - y) < 2 } == true }, "\(before) \(now)")
    }

    /// A pause while a page is on its way: what waits is shown, the one on its way waits in its turn, and the count starts over.
    @Test func everyFlickGetsItsOwnPages() async throws {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        let scroll = try #require(host.scroll)
        for round in 1...3 {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            await host.settle(60)
            let content = host.frames.content, asked = host.requests
            for _ in 0..<2 { host.land(2); await host.settle(160) }
            #expect(abs(host.frames.content - content) < 100, "round \(round): waits while moving")
            #expect(host.requests == asked + 2, "round \(round): \(host.requests - asked)")
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            await host.settle(200)
            #expect(host.frames.content > content + 100, "round \(round): shown at the pause")
        }
    }

    /// Enough is enough: eight screens ahead, counting what waits.
    @Test func aBigPageIsEnough() async throws {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        let scroll = try #require(host.scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        host.land(120)
        await host.settle(300)
        #expect(host.requests == 1)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }

    @Test func aRequestThatBringsNothingDoesNotBlockTheNext() async {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        #expect(host.requests == 1)
        host.engine.historyTicks["c1", default: 0] += 1   // a page of hidden cards only
        await host.settle(300)
        #expect(host.requests == 2)
    }
}
