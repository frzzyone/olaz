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
    /// A loaded message to bring on screen (a pin of the pinned bar).
    @State private var jumpTarget: String?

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
                typingName: engine.typing[id],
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
                })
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
                header(subtitle: subtitle(last: loaded?.last))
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
        .onChange(of: ComposerDraft(text: draft, mentions: draftMentions, replyTo: replyTo)) { _, now in drafts?.keep(now, for: id) }
        .onChange(of: engine.failedDrafts.revision) { _, _ in restoreFailedDraft() }
        .onChange(of: loaded?.last?.id) { _, _ in markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: true) }
        .onChange(of: conversation.unread) { _, _ in markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: false) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { markReadIfNeeded(last: engine.messages[id]?.last, newIncomingOnly: false) }
        }
        // ⌘R: reply to the newest incoming message.
        .onChange(of: shell.replyTick) { _, _ in
            if let newest = engine.messages[id]?.last(where: { !$0.isMine && !$0.kind.isStandalone && $0.kind != .recalled }) { reply(newest) }
        }
    }

    /// Toolbar room kept free of the header: the call buttons, the info button and the "⋯" menu with their spacing.
    private static let toolbarButtonsRoom: CGFloat = 230

    /// Avatar, name and subtitle: the first toolbar item of the chat column.
    private func header(subtitle: String) -> some View {
        HStack(spacing: 10) {
            RemoteAvatar(url: conversation.avatar, name: conversation.displayName, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(conversation.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    MutedBell(conversationId: id, size: 11)
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(engine.typing[id] != nil ? AnyShapeStyle(TintShapeStyle()) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func subtitle(last: ChatMessage?) -> String {
        if let name = engine.typing[id] { return "\(name) đang soạn tin…" }
        if conversation.isGroup, conversation.members > 0 { return "\(conversation.members) thành viên" }
        if last?.isE2EE == true { return "Mã hóa đầu cuối" }
        return ""
    }

    /// Marks read only when there is something unread: `unread > 0`, or an incoming
    /// last message whose id has not been marked yet. Avoids redundant server round trips.
    private func markReadIfNeeded(last: ChatMessage?, newIncomingOnly: Bool) {
        guard scenePhase == .active, engine.openConversationId == id else { return }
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

    /// A pin of the pinned bar: its message when it is loaded, a poll's detail, otherwise its full text.
    private func openPin(_ item: PinnedItem) {
        switch item.kind {
        case .message:
            if let target = item.message(in: engine.messages[id] ?? []) {
                jumpTarget = target.id
            } else {
                CardActionCenter.shared.show("Tin nhắn đã ghim chưa được tải. Kéo lên để xem tin nhắn cũ hơn.", in: id)
            }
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

    static func mayRequest(inBand: Bool, hasMore: Bool, loading: Bool, held: Int, count: Int, unattended: Int) -> Bool {
        inBand && hasMore && !loading && held < heldLimit && count > 0 && unattended < unattendedLimit
    }
}

/// Where the rows on screen are. Not observed: it changes with every scrolled frame.
@MainActor final class RowFrames {
    private var rows: [String: CGRect] = [:]
    /// The rows the scroll view reports as visible. A row that is gone leaves its last frame behind (its `onDisappear` can
    /// come after it is back, too), so the frames alone do not tell.
    var ids: Set<String> = []
    private(set) var top: CGFloat = 0
    private(set) var content: CGFloat = 0
    /// The height between the bars above and below the list, which is what `frame(in: .scrollView)` and `scrollTo` go by.
    private(set) var visible: CGFloat = 0
    private(set) var fromBottom: CGFloat = 0
    /// When older messages were last put into the list: the scrolling that follows is not the reader's.
    var shownAt = Date.distantPast

    func set(_ id: String, _ frame: CGRect) { rows[id] = frame }

    func moved(top: CGFloat, content: CGFloat, visible: CGFloat, fromBottom: CGFloat) {
        (self.top, self.content, self.visible, self.fromBottom) = (top, content, visible, fromBottom)
        if rows.count > 300 { rows = rows.filter { ids.contains($0.key) } }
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
    @Binding var jumpTarget: String?
    var onReply: (ChatMessage) -> Void

    /// For tests: the rows' places, and what a request for older messages does instead of asking the engine.
    @State var frames = RowFrames()
    var requestOlder: ((String) -> Void)?

    @Environment(ZaloEngine.self) private var engine
    @Environment(ShellModel.self) private var shell

    @State private var cache = RowCache()
    @State private var atTop = false
    @State private var nearBottom = true
    @State private var lastContentHeight: CGFloat = 0
    @State private var loadingOlder = false
    @State private var olderTask: Task<Void, Never>?
    @State private var topId: String?
    @State private var inBand = false
    @State private var moving = false
    /// The first message shown while an older page is requested or waiting to be shown (`ChatHistory.shown`).
    @State private var heldFrom: String?
    @State private var heldPages = 0
    @State private var unattended = 0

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
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if loadingOlder, atTop {
                        ProgressView().controlSize(.small).padding(.vertical, 10)
                    }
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
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frames.set(m.id, $0) }
                        }
                    }
                    Color.clear.frame(height: 8).id("bottom")
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            // Only the initial offset is anchored; later size changes must not yank the view.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition(id: $topId, anchor: .top)
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { frames.ids = Set($0) }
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
                if unattended > 0, abs(m.content - frames.content) < 1, abs(m.top - frames.top) > 1,
                   Date.now.timeIntervalSince(frames.shownAt) > 0.3 { unattended = 0 }
                frames.moved(top: m.top, content: m.content, visible: m.visible - m.insets, fromBottom: m.fromBottom)
                if band != inBand { inBand = band }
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
                if phase == .interacting { unattended = 0 }
                if !moving { showOlder() }
                maybeLoadOlder()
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
                } else {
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
                guard old != nil else { return }
                if nearBottom || msgs.last?.isMine == true { scrollToBottom(proxy) }
            }
            .onChange(of: scrollToBottomTick) { _, _ in scrollToBottom(proxy) }
            .onChange(of: jumpTarget) { _, target in
                guard let target else { return }
                jumpTarget = nil
                (heldFrom, heldPages) = (nil, 0)   // it may be in a page that waits
                DispatchQueue.main.async { withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(target, anchor: .center) } }
            }
            // The tour's message step points at the newest row: make sure it exists in the lazy stack.
            .onChange(of: shell.tour) { _, step in if step == .message { scrollToBottom(proxy) } }
            .onAppear {
                DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onDisappear { olderTask?.cancel() }
            .overlay(alignment: .bottomTrailing) {
                if !nearBottom {
                    Button {
                        scrollToBottom(proxy)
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
            .animation(.snappy(duration: 0.2), value: nearBottom)
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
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
