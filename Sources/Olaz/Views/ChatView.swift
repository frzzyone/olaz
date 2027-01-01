import SwiftUI

/// Native chat pane for one conversation. All data comes from `ZaloEngine`.
struct ChatView: View {
    let conversation: ZaloEngine.ConversationSummary

    @Environment(ZaloEngine.self) private var engine
    @Environment(ShellModel.self) private var shell
    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = ""
    @State private var draftMentions: [Mention] = []
    @State private var replyTo: ChatMessage?
    /// Where the text typed here is kept for the next visit: the box of the account this pane was opened for.
    @State private var drafts: ConversationDrafts?
    @State private var focusTick = 0
    @State private var sendTick = 0
    @State private var notice: SendNotice?
    @State private var lastMarkedId: String?
    /// Width of the chat column; the header's room in the toolbar is what the buttons leave of it.
    @State private var columnWidth: CGFloat = 400
    /// A loaded message to bring on screen.
    @State private var jumpTarget: JumpTarget?

    @State private var showTask: Task<Void, Never>?

    private enum SendNotice { case restored, unconfirmed, like }

    private var id: String { conversation.id }

    var body: some View {
        @Bindable var shell = shell
        let loaded = engine.messages[id]
        Group {
            if let loaded {
                if loaded.isEmpty {
                    ContentUnavailableView {
                        Label("Chưa có tin nhắn", systemImage: "bubble.left")
                    } description: {
                        Text("Tin nhắn cũ nằm trên điện thoại của bạn. Đồng bộ để xem lịch sử trò chuyện với \(conversation.displayName) trên máy tính.")
                    } actions: {
                        if engine.canStartTransfer {
                            Button("Đồng bộ tin nhắn", systemImage: "iphone.and.arrow.forward") { engine.startTransfer() }
                                .buttonStyle(.glassProminent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .tourAnchor(.message, arrowEdge: .trailing)
                } else {
                    MessageList(conversation: conversation, scrollToBottomTick: sendTick, jumpTarget: $jumpTarget, onReply: reply)
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Đang tải tin nhắn…").font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tourAnchor(.message, arrowEdge: .trailing)
            }
        }
        .background { ChatWallpaperBackground() }
        .safeAreaBar(edge: .top, spacing: 0) {
            PinnedBar(conversationId: id, open: openPin)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            ChatComposer(
                name: conversation.displayName,
                conversationId: id,
                isGroup: conversation.isGroup,
                draft: $draft,
                mentions: $draftMentions,
                replyTo: $replyTo,
                focusTick: focusTick,
                send: send,
                sendLike: {
                    sendTick += 1
                    Task {
                        switch await engine.sendTextOutcome("👍", to: id) {
                        case .sent: break
                        case .failed: notice = .like
                        case .unconfirmed: CardActionCenter.shared.show(CardActionOutcome.noAnswerText, in: id)
                        }
                    }
                },
                keep: { [drafts] now in drafts?.keep(now, for: id) })
        }
        .alert(notice == .unconfirmed ? "Chưa xác nhận được tin nhắn" : "Chưa gửi được tin nhắn", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            switch notice {
            case .like: Text("Không gửi được biểu tượng 👍. Hãy thử lại.")
            case .unconfirmed: Text("Zalo chưa phản hồi nên tin nhắn có thể đã được gửi. Nội dung được giữ trong ô soạn thảo, hãy kiểm tra lại cuộc trò chuyện trước khi gửi lại.")
            case .restored, nil: Text("Nội dung đã được trả lại vào ô soạn thảo. Hãy thử gửi lại.")
            }
        }
        .toolbar {
            // macOS 27 lays the detail column's toolbar items out from its leading edge, so the header (avatar, name, subtitle)
            // is the first item, like Mail's, and the flexible spacer keeps the buttons at the trailing edge. A toolbar item has a
            // fixed ideal width, so the header is capped at what the column leaves beside the buttons, or a long name would push
            // them into the overflow menu; the name truncates instead.
            ToolbarItem(placement: .primaryAction) {
                ChatHeader(conversation: conversation, e2ee: loaded?.last?.isE2EE == true)
                    .frame(maxWidth: max(0, columnWidth - Self.toolbarButtonsRoom), alignment: .leading)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                ChatCallButtons(conversation: conversation)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    shell.toggleInspector()
                } label: {
                    Label("Thông tin", systemImage: "sidebar.right")
                }
                .help("Thông tin (⌥⌘I)")
                .tourAnchor(.toolbar, arrowEdge: .bottom)
                ConversationHeaderMenu(conversationId: id)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
        .cardActionPresenter()
        .messageActionPresenter(conversationId: id)
        .onAppear {
            focusTick += 1
            restoreDraft()
            restoreFailedDraft()
            markReadIfNeeded(last: loaded?.last, newIncomingOnly: false)
        }
        .onChange(of: shell.showInChat, initial: true) { _, _ in takeShowRequest() }
        .onChange(of: loaded == nil) { _, _ in takeShowRequest() }
        .onChange(of: engine.failedDrafts.revision) { _, _ in restoreFailedDraft() }
        .onChange(of: loaded?.last?.id) { _, _ in markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: true) }
        .onChange(of: engine.awayFromNewest.contains(id)) { _, _ in markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: false) }
        .onChange(of: conversation.unread) { _, _ in markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: false) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: false)
        }
        // ⌘R: reply to the newest incoming message.
        .onChange(of: shell.replyTick) { _, _ in
            if let newest = engine.messages[id]?.last(where: { !$0.isMine && !$0.kind.isStandalone && $0.kind != .recalled }) { reply(newest) }
        }
    }

    /// Toolbar room kept free of the header: the call buttons, the info button and the "⋯" menu with their spacing.
    private static let toolbarButtonsRoom: CGFloat = 230

    /// Marks read only when there is something unread: `unread > 0`, or an incoming
    /// last message whose id has not been marked yet. Avoids redundant server round trips.
    /// Read means seen: on macOS a visible window stays `.active` behind another app, where nobody reads it.
    static func mayMarkRead(scene: ScenePhase, appActive: Bool, open: Bool, away: Bool) -> Bool {
        scene == .active && appActive && open && !away
    }

    private func markReadIfNeeded(last: ChatMessage?, newIncomingOnly: Bool) {
        // Away from the newest, what is unread is not on screen.
        guard Self.mayMarkRead(scene: scenePhase, appActive: NSApp.isActive, open: engine.openConversationId == id,
                               away: engine.awayFromNewest.contains(id)) else { return }
        if let last, !last.isMine, last.id != lastMarkedId, newIncomingOnly || conversation.unread > 0 {
            lastMarkedId = last.id
            engine.markRead(id)
        } else if !newIncomingOnly, conversation.unread > 0 {
            engine.markRead(id)
        }
        if lastMarkedId == nil { lastMarkedId = last?.id }
    }

    private func reply(_ message: ChatMessage) {
        replyTo = message
        focusTick += 1
    }

    /// "Show in chat" from the shared media list or the viewer, once this chat is there.
    private func takeShowRequest() {
        guard engine.messages[id] != nil, let message = shell.takeShowRequest(for: id) else { return }
        show(message, loaded: false)
    }

    /// Brings a message on screen; one that is not loaded is loaded with the messages around it.
    /// `loaded`: the list that is here is the chat's; one that is only being opened can still hold an earlier window.
    private func show(_ message: String, loaded: Bool = true) {
        guard engine.mayShowMessages(of: id) else { return }
        if loaded, engine.messages[id]?.contains(where: { $0.id == message }) == true { jumpTarget = JumpTarget(id: message, animated: true); return }
        let id = id
        showTask?.cancel()
        showTask = Task {
            let outcome = await engine.showMessage(message, in: id)
            guard !Task.isCancelled, shell.selection == id else { return }
            if case .shown(let row) = outcome { jumpTarget = JumpTarget(id: row, animated: false) }
            if let notice = outcome.notice { CardActionCenter.shared.show(notice, in: id) }
        }
    }

    /// A pin of the pinned bar: its message, a poll's detail, otherwise its full text.
    private func openPin(_ item: PinnedItem) {
        switch item.kind {
        case .message:
            show(item.message(in: engine.messages[id] ?? [])?.id ?? (item.msgId.isEmpty ? item.cliMsgId : item.msgId))
        case .poll:
            if let pollId = item.ref.split(separator: ":").last.map(String.init), !pollId.isEmpty {
                CardActionCenter.shared.poll = PollRequest(conversationId: id, pollId: pollId)
            }
        case .note, .link, .reminder:
            CardActionCenter.shared.show(item.title.isEmpty ? item.label : item.title, in: id)
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Untrimmed draft: the engine re-bases mention offsets when it trims.
        let (sentDraft, sentMentions, sentReply) = (draft, draftMentions, replyTo)
        draft = ""
        draftMentions = []
        replyTo = nil
        sendTick += 1
        let (engine, id, session) = (engine, id, engine.failedDrafts.saved)
        Task {
            let outcome = await engine.sendTextOutcome(sentDraft, to: id, quoting: sentReply?.id, mentions: sentMentions)
            guard outcome != .sent else { return }
            // Not sent, or not known to be. The view may be gone by now (conversation switched): the engine keeps the text and the
            // composer shown for this conversation takes it back (`restoreFailedDraft`).
            engine.failedDrafts.stash(ComposerDraft(text: sentDraft, mentions: sentMentions, replyTo: sentReply), for: id,
                                      unconfirmed: outcome == .unconfirmed, from: session)
        }
    }

    private func restoreDraft() {
        drafts = engine.failedDrafts.saved
        guard draft.isEmpty, let kept = drafts?.draft(for: id) else { return }
        draft = kept.text
        draftMentions = kept.mentions
        replyTo = kept.replyTo
    }

    /// Puts a failed draft back after whatever is in the composer now (typed meanwhile, or restored earlier);
    /// a reply target chosen meanwhile wins.
    private func restoreFailedDraft() {
        guard let (failed, showsNotice, unconfirmed) = engine.failedDrafts.takeWithNotice(for: id) else { return }
        let merged = ComposerDraft(text: draft, mentions: draftMentions, replyTo: replyTo).appending(failed)
        draft = merged.text
        draftMentions = merged.mentions
        replyTo = merged.replyTo
        if showsNotice { notice = unconfirmed ? .unconfirmed : .restored }
    }
}

// MARK: - Row model (memoized)

struct ChatRow: Identifiable {
    enum Kind {
        case day(Date)
        case message(ChatMessage, first: Bool, last: Bool, status: Bool)
    }
    /// Prefix of a day separator's id; the rest is the id of the day's first message.
    static let dayPrefix = "day-"
    let id: String
    let kind: Kind

    /// The row to bring back to the top after older history was prepended: the row that was there, unless it is gone. A
    /// day separator is keyed by the day's first message, so older messages of that same day replace it; its message
    /// stays.
    static func restoreTarget(_ saved: String?, fallback: String, in rows: [ChatRow]) -> String {
        guard let saved else { return fallback }
        if rows.contains(where: { $0.id == saved }) { return saved }
        if saved.hasPrefix(dayPrefix) {
            let message = String(saved.dropFirst(dayPrefix.count))
            if rows.contains(where: { $0.id == message }) { return message }
        }
        return fallback
    }
}

/// Rebuilds rows only when the message array actually changed.
private final class RowCache {
    private var source: [ChatMessage] = []
    private var rows: [ChatRow] = []

    func rows(for msgs: [ChatMessage]) -> [ChatRow] {
        if msgs == source { return rows }
        source = msgs
        rows = Self.build(msgs)
        return rows
    }

    private static func build(_ msgs: [ChatMessage]) -> [ChatRow] {
        let cal = ChatFormat.calendar
        let days = msgs.map { cal.startOfDay(for: $0.date) }
        // Notices / e-cards are not bubbles: they never carry the status line and do not take part in grouping.
        let lastMineId = msgs.last(where: { $0.isMine && !$0.kind.isStandalone })?.id
        func grouped(_ i: Int, _ j: Int) -> Bool {
            let a = msgs[i], b = msgs[j]
            if a.kind.isStandalone || b.kind.isStandalone { return false }
            return a.senderId == b.senderId && a.isMine == b.isMine
                && abs(b.date.timeIntervalSince(a.date)) < 300 && days[i] == days[j]
        }
        var out: [ChatRow] = []
        out.reserveCapacity(msgs.count + 8)
        for i in msgs.indices {
            let m = msgs[i]
            if i == 0 || days[i - 1] != days[i] {
                out.append(ChatRow(id: ChatRow.dayPrefix + m.id, kind: .day(m.date)))
            }
            let first = i == 0 || !grouped(i - 1, i)
            let last = i == msgs.count - 1 || !grouped(i, i + 1)
            out.append(ChatRow(id: m.id, kind: .message(m, first: first, last: last, status: m.id == lastMineId)))
        }
        return out
    }
}

// MARK: - Message list

/// A message to bring on screen; not animated when the list around it is new.
struct JumpTarget: Equatable { var id: String, animated: Bool }

/// When older messages are requested and shown: ahead of a reader who scrolls back, and without moving what they read.
enum ChatHistory {
    /// Pages requested without any scrolling before it stops (a position that could not be restored must not page on and on).
    static let unattendedLimit = 5
    /// Pages that wait for the view to rest, while it moves.
    static let heldLimit = 5

    /// Within eight screens of the oldest message (a page takes 0.5 to 0.9 s, and a flick covers one in less). Next to the newest messages only 120 points: a chat that is merely
    /// opened requests nothing beyond what fills the view.
    static func wantsOlder(top: CGFloat, visible: CGFloat, fromBottom: CGFloat) -> Bool {
        top < (fromBottom < 160 ? 120 : max(120, visible * 8))
    }

    /// The messages from `first` on: older ones that arrived since it was noted are held back.
    static func shown(_ all: [ChatMessage], from first: String?) -> [ChatMessage] {
        guard let first, let index = all.firstIndex(where: { $0.id == first }), index > 0 else { return all }
        return Array(all[index...])
    }

    static func mayShow(moving: Bool, atTop: Bool) -> Bool { !moving || atTop }

    /// For `scrollTo`: where a row of this height has to be anchored for its top to be at `y`.
    static func anchor(y: CGFloat, height: CGFloat, visible: CGFloat) -> UnitPoint? {
        abs(visible - height) < 1 ? nil : UnitPoint(x: 0.5, y: y / (visible - height))
    }

    /// After a jump the newer messages load ahead the same way.
    static func wantsNewer(fromBottom: CGFloat, visible: CGFloat) -> Bool { fromBottom < max(120, visible * 8) }

    static func mayRequest(inBand: Bool, hasMore: Bool, loading: Bool, held: Int, count: Int, unattended: Int) -> Bool {
        inBand && hasMore && !loading && held < heldLimit && count > 0 && unattended < unattendedLimit
    }
}

/// Where the rows on screen are. Not observed: it changes with every scrolled frame.
@MainActor final class RowFrames {
    private var rows: [String: CGRect] = [:]
    /// The rows in the lazy stack now, from their own appear / disappear: a row that is gone leaves its last frame behind, so
    /// the frames alone do not tell. Counted, since a row can appear again before the old one says it is gone. (The scroll
    /// view's report of visible targets was empty or stale right when an older page landed: the view then jumped.)
    var ids: Set<String> = []
    private var appearances: [String: Int] = [:]
    func appeared(_ id: String) {
        appearances[id, default: 0] += 1
        ids.insert(id)
    }
    func disappeared(_ id: String) {
        let left = (appearances[id] ?? 0) - 1
        appearances[id] = left > 0 ? left : nil
        if left <= 0 { ids.remove(id) }
    }
    private(set) var top: CGFloat = 0
    private(set) var content: CGFloat = 0
    /// The height between the bars above and below the list, which is what `frame(in: .scrollView)` and `scrollTo` go by.
    private(set) var visible: CGFloat = 0
    private(set) var fromBottom: CGFloat = 0
    /// When older messages were last put into the list: the scrolling that follows is not the reader's.
    var shownAt = Date.distantPast
    /// The row kept in place after older messages were put in, where it has to stay, until when: the rows put in above are
    /// measured after it was placed, and moved it by up to a few hundred points.
    var pin: (id: String, y: CGFloat, until: Date)?

    /// Where the pinned row has to go back to, when this frame of it is not where it was kept.
    func drift(of id: String, _ frame: CGRect, now: Date = .now) -> CGFloat? {
        guard let pin, pin.id == id else { return nil }
        guard now < pin.until else { self.pin = nil; return nil }
        return abs(frame.minY - pin.y) > 1 ? pin.y : nil
    }

    func set(_ id: String, _ frame: CGRect) { rows[id] = frame }

    func moved(top: CGFloat, content: CGFloat, visible: CGFloat, fromBottom: CGFloat) {
        (self.top, self.content, self.visible, self.fromBottom) = (top, content, visible, fromBottom)
        if rows.count > 300 { rows = rows.filter { ids.contains($0.key) } }
    }

    /// For the log: what the visible rows looked like when none had its top on screen (numbers only).
    var described: String {
        let seen = rows.filter { ids.contains($0.key) }.values.map { "\(Int($0.minY))+\(Int($0.height))" }.sorted()
        return "visible \(ids.count) (\(seen.count) measured: \(seen.prefix(6).joined(separator: " "))), view \(Int(visible)), top \(Int(top))"
    }

    /// The rows whose top is on screen.
    var onScreen: [String: CGRect] {
        rows.filter { ids.contains($0.key) && $0.value.minY >= 0 && $0.value.minY < visible }
    }

    /// The first of them that is still in the list.
    func place(in ids: Set<String>) -> (id: String, frame: CGRect)? {
        onScreen.filter { ids.contains($0.key) }.min { $0.value.minY < $1.value.minY }.map { ($0.key, $0.value) }
    }
}

struct MessageList: View {
    let conversation: ZaloEngine.ConversationSummary
    let scrollToBottomTick: Int
    @Binding var jumpTarget: JumpTarget?
    var onReply: (ChatMessage) -> Void

    /// For tests: the rows' places, and what a request for older messages does instead of asking the engine.
    @State var frames = RowFrames()
    var requestOlder: ((String) -> Void)?
    var requestNewer: ((String) async -> ZaloEngine.NewerOutcome)?
    var requestNewest: ((String) async -> Bool)?

    @Environment(ZaloEngine.self) private var engine
    @Environment(ShellModel.self) private var shell

    @State private var cache = RowCache()
    @State private var atTop = false
    @State private var nearBottom = true
    @State private var lastContentHeight: CGFloat = 0
    /// The height between the bars above and below the list.
    @State private var viewport: CGFloat = 0
    @State private var loadingOlder = false
    @State private var olderTask: Task<Void, Never>?
    @State private var topId: String?
    @State private var inBand = false
    @State private var moving = false
    /// The first message shown while an older page is requested or waiting to be shown (`ChatHistory.shown`).
    @State private var heldFrom: String?
    @State private var heldPages = 0
    @State private var unattended = 0
    /// After a jump (`ZaloEngine.awayFromNewest`): the newer page that is on its way, and whether the last one brought anything.
    @State private var inNewerBand = false
    @State private var loadingNewer = false
    @State private var newerEnded = false
    @State private var returning = false

    private var id: String { conversation.id }

    private struct Metrics: Equatable {
        var top: CGFloat
        var fromBottom: CGFloat
        var content: CGFloat
        var visible: CGFloat
        var insets: CGFloat
    }

    var body: some View {
        let all = engine.messages[id] ?? []
        let msgs = ChatHistory.shown(all, from: heldFrom)
        let rows = cache.rows(for: msgs)
        let hasMore = engine.hasMoreHistory[id] ?? false
        let newestId = msgs.last?.id
        let away = engine.awayFromNewest.contains(id)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        switch row.kind {
                        case .day(let date):
                            DaySeparator(date: date)
                        case .message(let m, let first, let last, let status):
                            MessageRow(message: m, isGroup: conversation.isGroup,
                                       firstInGroup: first, lastInGroup: last, showStatus: status,
                                       isNewest: m.id == newestId,
                                       onReply: onReply,
                                       onReact: { emoji, msg in engine.react(emoji, to: msg.id, in: id) })
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame in
                                    frames.set(m.id, frame)
                                    // Moved by rows measured above it, not by the reader: back where it was kept, in the same frame.
                                    if !moving, let y = frames.drift(of: m.id, frame),
                                       let anchor = ChatHistory.anchor(y: y, height: frame.height, visible: frames.visible) {
                                        proxy.scrollTo(m.id, anchor: anchor)
                                    }
                                }
                                .onAppear { frames.appeared(m.id) }
                                .onDisappear { frames.disappeared(m.id) }
                        }
                    }
                    Color.clear.frame(height: 8).id("bottom")
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
                .padding(.top, 8)
                // A chat shorter than the view sits at the bottom, by the composer: when it grows past the view, nothing moves.
                .frame(minHeight: viewport, alignment: .bottom)
            }
            // Spinners float over the list: a row that comes and goes would move the messages.
            .overlay(alignment: .top) {
                if loadingOlder, atTop { ProgressView().controlSize(.small).padding(.vertical, 10) }
            }
            .overlay(alignment: .bottom) {
                if away, loadingNewer, nearBottom { ProgressView().controlSize(.small).padding(.vertical, 10) }
            }
            // Only the initial offset is anchored; later size changes must not yank the view.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition(id: $topId, anchor: .top)
            .scrollEdgeEffectStyle(.hard, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .onScrollGeometryChange(for: Metrics.self) { geo in
                Metrics(top: geo.contentOffset.y + geo.contentInsets.top,
                        fromBottom: geo.contentSize.height - geo.visibleRect.maxY,
                        content: geo.contentSize.height,
                        visible: geo.visibleRect.height,
                        insets: geo.contentInsets.top + geo.contentInsets.bottom)
            } action: { _, m in
                let top = m.top < 120
                let band = ChatHistory.wantsOlder(top: m.top, visible: m.visible, fromBottom: m.fromBottom)
                // A mouse wheel has no scroll phases, so the reader's scrolling is told by the position as well.
                if unattended > 0 || newerEnded, abs(m.top - frames.top) > 1, Date.now.timeIntervalSince(frames.shownAt) > 0.3 {
                    // Rows that were only guessed at are measured as they come on screen, so the height changes under a slow reader.
                    newerEnded = false
                    if abs(m.content - frames.content) < 1 { unattended = 0 }
                }
                frames.moved(top: m.top, content: m.content, visible: m.visible - m.insets, fromBottom: m.fromBottom)
                if abs(viewport - (m.visible - m.insets)) >= 1 { viewport = max(0, m.visible - m.insets) }
                if band != inBand { inBand = band }
                let newer = ChatHistory.wantsNewer(fromBottom: m.fromBottom, visible: m.visible)
                if newer != inNewerBand { inNewerBand = newer }
                if top != atTop { atTop = top }
                // Only user scrolling (not content growth) changes "near bottom".
                if abs(m.content - lastContentHeight) < 1 {
                    let near = m.fromBottom < 160
                    if near != nearBottom { nearBottom = near }
                }
                lastContentHeight = m.content
            }
            .onScrollPhaseChange { _, phase in
                moving = phase != .idle
                if phase == .interacting { unattended = 0; newerEnded = false; frames.pin = nil }
                if !moving { showOlder() }
                maybeLoadOlder()
                maybeLoadNewer()
            }
            .onChange(of: inNewerBand) { _, _ in maybeLoadNewer() }
            .onChange(of: newerEnded) { _, _ in maybeLoadNewer() }
            .onChange(of: loadingNewer) { _, _ in maybeLoadNewer() }
            .onChange(of: away) { _, now in
                newerEnded = false
                if now { maybeLoadNewer() } else if returning { settle(on: "bottom", .bottom, proxy) }
                returning = false
            }
            .onChange(of: inBand) { _, _ in maybeLoadOlder() }
            .onChange(of: atTop) { _, _ in showOlder(); maybeLoadOlder() }
            .onChange(of: unattended) { _, _ in maybeLoadOlder() }
            .onChange(of: hasMore) { _, now in
                if !now { endLoading() }
                maybeLoadOlder()
            }
            .onChange(of: all.first?.id) { _, _ in
                if heldFrom != nil { heldPages += 1 }
                endLoading()
                maybeLoadOlder()
            }
            .onChange(of: msgs.first?.id) { old, _ in
                // Older history was prepended: what is on screen stays where it is.
                guard let old, let idx = msgs.firstIndex(where: { $0.id == old }), idx > 0 else { return }
                frames.shownAt = .now
                if frames.content > frames.visible + 120 { unattended += 1 }
                if let row = frames.place(in: Set(msgs.map(\.id))),
                   let anchor = ChatHistory.anchor(y: row.frame.minY, height: row.frame.height, visible: frames.visible) {
                    proxy.scrollTo(row.id, anchor: anchor)
                    // Not at the newest: the bottom keeps its place there (on macOS 27 the pin then moved it by a few points).
                    if !nearBottom { frames.pin = (row.id, row.frame.minY, Date.now.addingTimeInterval(0.6)) }
                    checkPlace(row.id, row.frame.minY)
                } else {
                    EngineLog.shared.write("chat older shown without a row on screen: kept by \(topId == nil ? "the old first message" : "the top row"); \(frames.described), moving \(moving)")
                    let target = ChatRow.restoreTarget(topId, fallback: old, in: rows)
                    topId = target
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            .onChange(of: engine.historyTicks[id] ?? 0) { _, _ in
                // An older page arrived but every message in it is a hidden card: ask for the next one.
                endLoading()
                maybeLoadOlder()
            }
            .onChange(of: msgs.count) { _, _ in maybeLoadOlder() }
            .onChange(of: msgs.last?.id) { old, _ in
                // Away from the newest, what comes below is only further reading.
                guard old != nil, !away else { return }
                if nearBottom || msgs.last?.isMine == true { scrollToBottom(proxy) }
            }
            .onChange(of: scrollToBottomTick) { _, _ in toNewest(proxy) }
            .onChange(of: jumpTarget) { _, target in
                guard let target else { return }
                jumpTarget = nil
                (heldFrom, heldPages) = (nil, 0)   // it may be in a page that waits
                bring(target, proxy)
            }
            // The tour's message step points at the newest row: make sure it exists in the lazy stack.
            .onChange(of: shell.tour) { _, step in if step == .message { toNewest(proxy) } }
            .onAppear {
                DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onDisappear { olderTask?.cancel() }
            .overlay(alignment: .bottomTrailing) {
                if !nearBottom || away {
                    Button {
                        toNewest(proxy)
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold))
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .padding(14)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("Cuộn xuống tin nhắn mới nhất")
                }
            }
            .animation(.snappy(duration: 0.2), value: nearBottom || away)
        }
    }

    /// Diagnostics, without names or ids: a row that was kept in place while older messages went in, and is not there after all.
    private func checkPlace(_ row: String, _ y: CGFloat) {
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            // A chat shorter than the view only grows downwards.
            guard !moving, frames.content > frames.visible + 120 else { return }
            if let now = frames.onScreen[row]?.minY {
                if abs(now - y) > 40 { EngineLog.shared.write("chat older shown: the row on screen moved \(Int(now - y)) pt") }
            } else if !frames.ids.contains(row) {
                EngineLog.shared.write("chat older shown: the row on screen went off screen; \(frames.described)")
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func toNewest(_ proxy: ScrollViewProxy) {
        guard engine.awayFromNewest.contains(id) else { scrollToBottom(proxy); return }
        returning = true
        Task {
            guard await (requestNewest ?? engine.loadNewestMessages)(id) == false else { return }
            returning = false
            CardActionCenter.shared.show("Chưa tải được tin nhắn mới nhất. Hãy thử lại.", in: id)
        }
    }

    /// The heights of rows that were never on screen are guesses, so a place in a new list is aimed at again once it is close.
    private func settle(on target: String, _ anchor: UnitPoint, _ proxy: ScrollViewProxy) {
        Task {
            // On a busy Mac the new list takes a while to be laid out. A reader who scrolls meanwhile is left alone.
            var close = 0
            let end = Date.now.addingTimeInterval(1.5)
            while close < 3, Date.now < end, !moving {
                frames.shownAt = .now
                proxy.scrollTo(target, anchor: anchor)
                try? await Task.sleep(for: .milliseconds(60))
                if frames.ids.contains(target) { close += 1 }
                // macOS 27.3 lays out no row at all when the new list's place is about where the old one's was: the chat stayed blank.
                // Coming from its other end, it does.
                if frames.ids.isEmpty, !moving, let first = engine.messages[id]?.first?.id {
                    frames.shownAt = .now
                    proxy.scrollTo(first, anchor: .top)
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
        }
    }

    private func bring(_ target: JumpTarget, _ proxy: ScrollViewProxy) {
        Task {
            // The messages around it arrive on their own way.
            for _ in 0..<50 where engine.messages[id]?.contains(where: { $0.id == target.id }) != true { try? await Task.sleep(for: .milliseconds(20)) }
            guard !target.animated else {
                withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(target.id, anchor: .center) }
                return
            }
            settle(on: target.id, .center, proxy)
        }
    }

    private func maybeLoadNewer() {
        guard inNewerBand, !loadingNewer, !newerEnded, engine.awayFromNewest.contains(id) else { return }
        loadingNewer = true
        Task {
            let outcome = await (requestNewer ?? engine.loadNewerMessages)(id)
            newerEnded = outcome == .none
            // The page is in the list, and measured, before the next one is asked for; where nothing came, not at every step
            // the reader scrolls.
            try? await Task.sleep(for: .milliseconds(outcome == .grew ? 100 : 1000))
            loadingNewer = false
        }
    }

    private func mayRequest() -> Bool {
        let all = engine.messages[id] ?? [], shown = ChatHistory.shown(all, from: heldFrom).count
        // What waits counts as loaded: its height is a guess from what is shown.
        let waiting = shown > 0 ? frames.content / CGFloat(shown) * CGFloat(all.count - shown) : 0
        let wanted = inBand && ChatHistory.wantsOlder(top: frames.top + waiting, visible: frames.visible, fromBottom: frames.fromBottom)
        return ChatHistory.mayRequest(inBand: wanted, hasMore: engine.hasMoreHistory[id] ?? false, loading: loadingOlder, held: heldPages,
                                      count: all.count, unattended: unattended)
    }

    private func maybeLoadOlder() {
        guard mayRequest() else { return }
        olderTask?.cancel()
        olderTask = Task {
            // Near the newest messages the position is not settled while a chat opens.
            try? await Task.sleep(for: .milliseconds(nearBottom ? 250 : 30))
            guard !Task.isCancelled, mayRequest() else { return }
            if heldFrom == nil { heldFrom = engine.messages[id]?.first?.id }
            loadingOlder = true
            if let requestOlder { requestOlder(id) } else { engine.loadOlderMessages(id) }
            try? await Task.sleep(for: .seconds(6)) // give up the spinner if nothing arrives
            if !Task.isCancelled { endLoading() }
        }
    }

    /// The request is over, with or without a page.
    private func endLoading() {
        olderTask?.cancel()
        loadingOlder = false
        showOlder()
    }

    /// Puts the pages that arrived into the list, unless that would disturb a moving view.
    private func showOlder() {
        guard heldFrom != nil, ChatHistory.mayShow(moving: moving, atTop: atTop) else { return }
        heldFrom = loadingOlder ? engine.messages[id]?.first?.id : nil   // the one on its way waits in its turn
        heldPages = 0
    }
}

// MARK: - Day separator

/// "Hôm nay 09:41" in a small glass capsule; the time is the day's first loaded message.
private struct DaySeparator: View {
    let date: Date
    var body: some View {
        HStack(spacing: 4) {
            Text(ChatFormat.daySeparator(date)).fontWeight(.semibold)
            Text(ChatFormat.time(date))
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 11).padding(.vertical, 4)
        .glassEffect(.regular, in: Capsule())
        .frame(maxWidth: .infinity)
        .padding(.top, 14).padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Avatar, name and subtitle: the first toolbar item of the chat column. On its own, so that typing (in any chat: `engine.typing`
/// is one dictionary) redraws only this and not the chat.
private struct ChatHeader: View {
    let conversation: ZaloEngine.ConversationSummary
    let e2ee: Bool
    @Environment(ZaloEngine.self) private var engine

    var body: some View {
        let typing = engine.typing[conversation.id]
        HStack(spacing: 10) {
            RemoteAvatar(url: conversation.avatar, name: conversation.displayName, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(conversation.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    MutedBell(conversationId: conversation.id, size: 11)
                }
                let subtitle = Self.subtitle(typing: typing, conversation: conversation, e2ee: e2ee)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(typing != nil ? AnyShapeStyle(TintShapeStyle()) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    static func subtitle(typing: String?, conversation: ZaloEngine.ConversationSummary, e2ee: Bool) -> String {
        if let typing { return "\(typing) đang soạn tin…" }
        if conversation.isGroup, conversation.members > 0 { return "\(conversation.members) thành viên" }
        if e2ee { return "Mã hóa đầu cuối" }
        return ""
    }
}
