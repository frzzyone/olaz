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

    /// Which rows are on screen comes from the rows' own appear / disappear (the scroll view's report of visible targets is
    /// empty or stale right when a page lands). The lazy stack can show a row again before the old one says it is gone.
    @Test func rowsOnScreenAreTheOnesThatAppeared() {
        let frames = RowFrames()
        frames.moved(top: 0, content: 2000, visible: 500, fromBottom: 1500)
        frames.set("a", CGRect(x: 0, y: 50, width: 100, height: 40))
        frames.set("b", CGRect(x: 0, y: 90, width: 100, height: 40))
        frames.appeared("a"); frames.appeared("b")
        #expect(frames.place(in: ["a", "b"])?.id == "a")
        frames.appeared("a"); frames.disappeared("a")   // back before the old one left
        #expect(frames.place(in: ["a", "b"])?.id == "a")
        frames.disappeared("a")
        #expect(frames.place(in: ["a", "b"])?.id == "b")
        frames.disappeared("b"); frames.disappeared("b")
        frames.appeared("b")
        #expect(frames.place(in: ["a", "b"])?.id == "b", "one appear after extra disappears is on screen")
    }

    /// After older messages are put in, the row kept in place goes back if rows measured above move it, for a short while only.
    @Test func theKeptRowGoesBackForAWhile() {
        let frames = RowFrames()
        let now = Date.now
        frames.pin = ("a", 100, now.addingTimeInterval(0.6))
        #expect(frames.drift(of: "a", CGRect(x: 0, y: 100.5, width: 10, height: 40), now: now) == nil, "where it was kept")
        #expect(frames.drift(of: "b", CGRect(x: 0, y: 300, width: 10, height: 40), now: now) == nil, "another row")
        #expect(frames.drift(of: "a", CGRect(x: 0, y: 302, width: 10, height: 40), now: now) == 100)
        #expect(frames.drift(of: "a", CGRect(x: 0, y: 302, width: 10, height: 40), now: now.addingTimeInterval(1)) == nil)
        #expect(frames.pin == nil, "over")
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
    @MainActor @Observable fileprivate final class Outside {
        var sends = 0
        var jump: JumpTarget?
    }
    private struct Listed: View {
        @Bindable var outside: Outside
        let make: (Int, Binding<JumpTarget?>) -> MessageList
        var body: some View { make(outside.sends, $outside.jump) }
    }
    @MainActor private final class Host {
        let engine = ZaloEngine(), frames = RowFrames(), window: NSWindow, outside = Outside()
        var requests = 0, newerAsked = 0, newestAsked = 0
        /// What a request for newer messages, or the newest, does.
        var newer: () async -> ZaloEngine.NewerOutcome = { .none }, newest: () async -> Bool = { false }
        private var lowest: Int
        init(count: Int = 50) {
            lowest = -count
            window = NSWindow(contentRect: NSRect(x: -9000, y: 0, width: 600, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            engine.messages["c1"] = (-count..<0).map(Fixture.message)
            engine.hasMoreHistory["c1"] = true
            let list = Listed(outside: outside) { [frames] sends, jump in
                MessageList(conversation: .init(id: "c1", isGroup: true, name: "c1", avatar: nil, pinned: false, members: 2, unread: 0, preview: nil),
                            scrollToBottomTick: sends, jumpTarget: jump, onReply: { _ in },
                            frames: frames, requestOlder: { [unowned self] _ in requests += 1 },
                            requestNewer: { [unowned self] _ in newerAsked += 1; return await newer() },
                            requestNewest: { [unowned self] _ in newestAsked += 1; return await newest() })
            }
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

    /// As seen live: small pages answered within a tenth of a second, one after another, while the reader rests.
    @Test func aRunOfPagesMovesNothing() async throws {
        let host = Host()
        await host.settle(800)
        await host.up(1800)
        await host.settle(200)
        let before = host.onScreen
        try #require(before.count > 1 && host.requests == 1)
        var landed = 0
        for _ in 0..<40 {
            if host.requests > landed { landed += 1; host.land(15) }
            await host.settle(100)
        }
        await host.settle(600)
        let now = host.onScreen
        let shifts = before.compactMap { id, y in now[id].map { abs($0 - y) } }
        #expect(shifts.count == before.count && (shifts.max() ?? 999) < 2, "after \(landed) pages: \(shifts) of \(before.count)")
    }

    /// A finger that keeps scrolling up to the top while small pages land one after another: each page goes in above what is
    /// on screen, which stays where the finger has it.
    @Test func scrollingToTheTopWhilePagesLand() async throws {
        let host = Host()
        await host.settle(800)
        let scroll = try #require(host.scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        var landed = 0, jumps: [String] = []
        for step in 0..<60 {
            let before = host.onScreen
            await host.up(60)
            if host.requests > landed { landed += 1; host.land(15) }
            await host.settle(40)
            let now = host.onScreen
            // A finger step moves everything by 60 points, nothing more.
            let shifts = before.compactMap { id, y in now[id].map { $0 - y } }
            if let worst = shifts.max(by: { abs($0 - 60) < abs($1 - 60) }), abs(worst) > 1, abs(worst - 60) > 30 { jumps.append("step \(step): \(Int(worst))") }   // 0: the step did not take (a slow Mac)
            if shifts.isEmpty, before.count > 1 { jumps.append("step \(step): nothing on screen stayed") }
        }
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await host.settle(300)
        #expect(jumps.isEmpty, "\(jumps)")
    }

    /// As on opening a chat: the first page of older messages comes right after the newest ones, before anything was measured.
    @Test(arguments: [0, 50, 150, 400])
    func aPageRightAfterOpeningKeepsTheNewest(_ wait: Int) async throws {
        let host = Host(count: 15)
        if wait > 0 { await host.settle(wait) }
        host.land(42)
        await host.settle(1000)
        #expect(host.frames.fromBottom < 60, "after \(wait) ms: \(Int(host.frames.fromBottom)) from the bottom")
    }

    /// As on opening a chat: messages come in at the bottom, then pages above, one after another.
    @Test func newMessagesThenPagesKeepTheNewest() async throws {
        let host = Host(count: 15)
        await host.settle(300)
        for n in 1...3 { host.engine.messages["c1"]?.append(Fixture.message(n)); await host.settle(100) }
        var landed = 0
        host.land(50)
        for _ in 0..<20 {
            if host.requests > landed { landed += 1; host.land(15) }
            await host.settle(100)
        }
        #expect(host.frames.fromBottom < 60, "\(Int(host.frames.fromBottom)) from the bottom after \(landed) more pages")
    }

    /// As when the official client trims its list to the newest 15 on a new message.
    @Test(arguments: [false, true])
    func theOldestGoingAwayMovesNothingOnScreen(_ reading: Bool) async throws {
        let host = Host(count: 300)
        await host.settle(800)
        if reading { await host.up(1800); await host.settle(300) }
        let before = host.onScreen
        let kept = Array((host.engine.messages["c1"] ?? []).suffix(15))
        host.engine.messages["c1"] = kept + [Fixture.message(1)]
        await host.settle(600)
        if reading {
            let now = host.onScreen, stayed = before.keys.filter { id in kept.contains { $0.id == id } }
            let shifts = stayed.compactMap { id in now[id].map { abs($0 - before[id]!) } }
            #expect((shifts.max() ?? 0) < 2, "\(shifts)")
        } else {
            #expect(host.frames.fromBottom < 60, "\(Int(host.frames.fromBottom)) from the bottom")
        }
    }

    /// As seen live: rows that went in above get their real height a moment later (a photo, a sticker). What is on screen stays.
    @Test(arguments: [false, true])
    func rowsAboveThatGrowMoveNothing(_ atNewest: Bool) async throws {
        let host = Host()
        await host.settle(800)
        if !atNewest { await host.up(1800); await host.settle(200) }
        host.land(15)
        await host.settle(100)
        let before = host.onScreen
        try #require(before.count > 1)
        // The page's messages grow, as their photos come.
        for n in (host.engine.messages["c1"] ?? []).prefix(15).indices {
            var m = host.engine.messages["c1"]![n]
            m.text += String(repeating: "\nmột dòng nữa", count: 6)
            host.engine.messages["c1"]![n] = m
        }
        await host.settle(800)
        let now = host.onScreen
        let shifts = before.compactMap { id, y in now[id].map { $0 - y } }
        #expect(shifts.count == before.count && (shifts.map(abs).max() ?? 999) < 2, "\(shifts.map { Int($0) })")
    }

    /// As seen live on opening a chat: its newest messages do not fill the view, and the first page makes it taller than the view.
    /// The messages that were there stay where they were, at the bottom.
    @Test(arguments: [2, 4])
    func aShortChatThatGrowsPastTheViewMovesNothing(_ count: Int) async throws {
        let host = Host(count: count)
        await host.settle(800)
        let before = host.onScreen
        try #require(host.frames.content <= host.frames.visible + 1, "\(Int(host.frames.content)) \(Int(host.frames.visible)) \(before.values.sorted().map { Int($0) })")
        host.land(15)
        await host.settle(800)
        try #require(host.frames.content > host.frames.visible + 120)
        let now = host.onScreen
        let shifts = before.compactMap { id, y in now[id].map { $0 - y } }
        // Up to a day separator or a sender's name that moves with older messages above (time zones differ); the jump was 57 to 273.
        #expect(shifts.count == before.count && (shifts.map(abs).max() ?? 999) < 20, "\(shifts.map { Int($0) }) of \(before.count); before \(before.values.sorted().map { Int($0) }) now \(now.filter { before[$0.key] != nil }.values.sorted().map { Int($0) }) visible \(Int(host.frames.visible)) top \(Int(host.frames.top)) fromBottom \(Int(host.frames.fromBottom))")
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

    // MARK: Away from the newest (after a jump)

    /// The list as a jump leaves it: a window around message `n`, with newer ones missing.
    private func away(around n: Int = -1000, _ host: Host) {
        host.engine.awayFromNewest = ["c1"]
        host.engine.messages["c1"] = (n - 17...n + 18).map(Fixture.message)
    }

    @Test func aJumpShowsTheMessage() async throws {
        for n in [-1000, -400] {
            let host = Host()
            await host.settle(800)
            host.newer = { .grew }   // pages that change nothing here
            away(around: n, host)
            host.outside.jump = JumpTarget(id: "m\(n)", animated: false)
            await host.settle(800)
            let y = try #require(host.onScreen["m\(n)"], "\(host.onScreen)")
            #expect(y > 40 && y < 560, "in the middle: \(y)")
            #expect(host.outside.jump == nil)
        }
    }

    /// Near the end of the new list, about where the old one was: macOS 27.3 left the chat blank.
    @Test(arguments: [-982, -985, -992]) func aJumpNearTheEndIsNotBlank(n: Int) async {
        let host = Host()
        await host.settle(600)
        away(host)
        host.outside.jump = JumpTarget(id: "m\(n)", animated: false)
        await host.settle(900)
        #expect(host.onScreen["m\(n)"] != nil && host.onScreen.count > 1, "\(host.onScreen)")
    }

    /// The answer can be there before the messages are.
    @Test func theMessageMayArriveAfterTheJump() async throws {
        let host = Host()
        await host.settle(800)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        await host.settle(200)
        away(host)
        await host.settle(800)
        #expect(host.onScreen["m-1000"] != nil)
    }

    @Test func newerMessagesLoadBelowWithoutMoving() async throws {
        let host = Host()
        await host.settle(800)
        var open: CheckedContinuation<Void, Never>?
        host.newer = {
            if host.newerAsked > 1 { return .none }
            await withCheckedContinuation { open = $0 }
            host.engine.messages["c1"]? += (-981 ... -932).map(Fixture.message)
            return .grew
        }
        away(host)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        await host.settle(800)
        #expect(host.newerAsked == 1, "one at a time")
        let before = host.onScreen, content = host.frames.content
        try #require(before.count > 1)
        open?.resume()
        await host.settle(600)
        #expect(host.frames.content > content + 1000)
        let now = host.onScreen
        #expect(before.allSatisfy { id, y in now[id].map { abs($0 - y) < 2 } == true }, "\(before) \(now)")
    }

    /// At the end of the window a page that lands is further reading, not a reason to scroll.
    @Test func atTheEndOfTheWindowNothingScrolls() async throws {
        let host = Host()
        await host.settle(800)
        var landed = false, open: CheckedContinuation<Void, Never>?
        host.newer = {
            guard !landed else { return .none }
            await withCheckedContinuation { open = $0 }
            landed = true
            host.engine.messages["c1"]? += (-981 ... -932).map(Fixture.message)
            return .grew
        }
        away(host)
        host.outside.jump = JumpTarget(id: "m-982", animated: false)   // the last one
        await host.settle(500)
        #expect(host.onScreen["m-982"] != nil && !landed)
        open?.resume()
        await host.settle(900)
        #expect(landed && host.onScreen["m-982"] != nil, "still there")
    }

    @Test func requestsForNewerStopWhenNothingComes() async {
        let host = Host()
        await host.settle(800)
        away(host)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        // On a slow Mac the layout settles late, and is taken for scrolling once.
        await host.settle(3000)
        let asked = host.newerAsked
        #expect((1...2).contains(asked), "\(asked)")
        await host.settle(3000)
        #expect(host.newerAsked == asked, "nobody scrolls")
    }

    /// Something else was loading: that is not the end.
    @Test func aRequestThatWasRefusedIsMadeAgain() async {
        let host = Host()
        await host.settle(800)
        host.newer = { host.newerAsked < 3 ? .busy : .none }
        away(host)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        await host.settle(4000)
        #expect(host.newerAsked == 3, "\(host.newerAsked)")
    }

    /// A mouse wheel has no scroll phases.
    @Test func scrollingAsksAgain() async {
        let host = Host()
        await host.settle(800)
        away(host)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        await host.settle(3000)
        let asked = host.newerAsked
        for _ in 0..<15 where host.newerAsked == asked { await host.up(120); await host.settle(400) }
        #expect(host.newerAsked > asked)
    }

    @Test func atTheNewestNothingNewerIsAskedFor() async {
        let host = Host()
        await host.settle(1000)
        #expect(host.newerAsked == 0 && host.newestAsked == 0)
    }

    /// Sending, or the button, returns: the newest messages replace the window and are shown.
    @Test func backToTheNewest() async {
        let host = Host()
        await host.settle(800)
        host.newer = { .grew }
        host.newest = {
            host.engine.awayFromNewest = []
            host.engine.messages["c1"] = (-50..<0).map(Fixture.message)
            return true
        }
        away(host)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        await host.settle(800)
        host.outside.sends += 1
        await host.settle(900)
        #expect(host.newestAsked == 1)
        #expect(host.onScreen["m-1"] != nil, "\(host.onScreen)")
        // At the newest, sending only scrolls.
        host.outside.sends += 1
        await host.settle(300)
        #expect(host.newestAsked == 1)
    }

    /// Scrolled down to the newest by hand: nothing jumps.
    @Test func reachingTheNewestByScrollingMovesNothing() async throws {
        let host = Host()
        await host.settle(800)
        var open: CheckedContinuation<Void, Never>?
        host.newer = {
            await withCheckedContinuation { open = $0 }
            host.engine.awayFromNewest = []
            host.engine.messages["c1"]? += (-981 ... -960).map(Fixture.message)
            return .grew
        }
        away(host)
        host.outside.jump = JumpTarget(id: "m-1000", animated: false)
        await host.settle(800)
        let before = host.onScreen
        try #require(before.count > 1)
        open?.resume()
        await host.settle(600)
        let now = host.onScreen
        #expect(before.allSatisfy { id, y in now[id].map { abs($0 - y) < 2 } == true }, "\(before) \(now)")
        #expect(host.newerAsked == 1)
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
