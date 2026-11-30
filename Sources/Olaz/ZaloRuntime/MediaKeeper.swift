import Foundation

/// Keeps the account's media in the folder the user chose: finds new media messages, takes the file that is already on this
/// Mac, and copies it. Off until the user turns it on. See `openspec/changes/persistent-media`.
@MainActor
@Observable
final class MediaKeeper {
    enum Pause: String { case folderMissing, otherFolder, refused, noSpace, hiddenUnknown, unreadable, damaged }
    enum Status: Equatable { case off, idle, working, paused(Pause) }

    /// What the keeper needs to know of the app, asked each time.
    struct Surroundings {
        /// Nil while the hidden list is unknown.
        var isHidden: (String) -> Bool?
        var chatName: (String) -> String?
        var data: URL = ZaloPlatform.defaultUserData
    }

    private(set) var status = Status.off
    private(set) var counts = KeptMedia.Counts()
    private(set) var folder: URL?
    var isOn: Bool { status != .off }

    nonisolated static let shelf: TimeInterval = 14 * 86400

    @ObservationIgnored private let localMedia: LocalMedia
    @ObservationIgnored private let directory: URL
    @ObservationIgnored var surroundings = Surroundings(isHidden: { _ in nil }, chatName: { _ in nil })
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var store: KeptMedia?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var running = false
    /// Changes with each account, so that work that was waiting knows it is no longer wanted.
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var lastListed: Date?
    /// Tests run passes themselves.
    @ObservationIgnored var interval: TimeInterval? = 180

    init(localMedia: LocalMedia, directory: URL? = nil) {
        self.localMedia = localMedia
        self.directory = directory ?? ZaloPlatform.defaultUserData.deletingLastPathComponent().appendingPathComponent("local-media", isDirectory: true)
    }

    private func indexURL(_ account: String) -> URL { directory.appendingPathComponent(account + ".kept.sqlite") }

    // MARK: Account

    func use(account id: String) {
        guard id != account else { return }
        clear()
        guard LocalMedia.isAccountId(id) else { return }
        account = id
        do {
            store = try KeptMedia(url: indexURL(id), account: id, create: false)
        } catch {
            // Shown as not working. A damaged index is never replaced: it knows what is in the folder.
            status = .paused(.damaged)
            return
        }
        guard let store else { return }
        folder = store.folder.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        showKept()
        if store.isOn { status = .idle; start() }
    }

    /// Sign-out: work stops, the files stay.
    func clear() {
        loop?.cancel()
        loop = nil
        session = UUID()
        account = nil
        store = nil
        folder = nil
        lastListed = nil
        counts = KeptMedia.Counts()
        status = .off
        localMedia.useKept(nil)
    }

    // MARK: The user's choices

    /// Makes `url` the folder (an empty one, or this account's) and starts keeping.
    func turnOn(folder url: URL) async throws {
        guard let account else { throw MediaFolder.Failure.missing }
        let session = session
        // A folder is only made where none is in use: never in place of one that is missing, and another folder would hold
        // none of what the index says is kept (that is a change of folder, which copies).
        let before = store?.folder, hasKept = store.map { !$0.paths().isEmpty } ?? false
        let opened = try await Task.detached {
            if let before, before.path == url.path || hasKept { return try MediaFolder.open(at: url, account: account, id: before.id) }
            return try MediaFolder.create(at: url, account: account)
        }.value
        guard session == self.session else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store: KeptMedia
        if let known = self.store { store = known } else {
            guard let made = try KeptMedia(url: indexURL(account), account: account, create: true) else { return }
            store = made
        }
        store.folder = .init(path: url.path, id: opened.marker.id)
        store.isOn = true
        self.store = store
        folder = url
        lastListed = nil
        status = .idle
        showKept()
        start()
    }

    /// Nothing more is kept; what is kept stays and is shown.
    func turnOff() {
        store?.isOn = false
        loop?.cancel()
        loop = nil
        status = .off
    }

    func retryFailed() {
        store?.retryFailed()
        counts = store?.counts() ?? counts
        start()
    }

    private func showKept() {
        guard let store, let folder else { return }
        counts = store.counts()
        localMedia.useKept(.init(root: folder.path, paths: store.paths()))
    }

    private func start() {
        loop?.cancel()
        guard let interval else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pass()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    // MARK: Keeping

    private func allowed(_ conv: String) -> Bool { surroundings.isHidden(conv) == false }

    /// The folder as it is now, or the reason it cannot be used.
    private func openFolder(_ store: KeptMedia, _ account: String) async -> MediaFolder? {
        guard let chosen = store.folder else { status = .paused(.folderMissing); return nil }
        let url = URL(fileURLWithPath: chosen.path, isDirectory: true)
        let result = await Task.detached { Result { try MediaFolder.open(at: url, account: account, id: chosen.id) } }.value
        switch result {
        case .success(let folder): return folder
        case .failure(let error): pause(error); return nil
        }
    }

    private func pause(_ error: Error) {
        switch error as? MediaFolder.Failure {
        case .missing: status = .paused(.folderMissing)
        case .notOurs, .notEmpty: status = .paused(.otherFolder)
        case .noSpace: status = .paused(.noSpace)
        default: status = .paused(.refused)
        }
        log("paused \(status)")
    }

    /// One round: list what is new, keep what is on this Mac.
    func pass() async {
        guard !running, let store, let account, store.isOn else { return }
        running = true
        defer { running = false }
        let session = session
        func current() -> Bool { session == self.session && store.isOn && !Task.isCancelled }

        guard let folder = await openFolder(store, account), current() else { return }
        guard surroundings.isHidden("") != nil else { status = .paused(.hiddenUnknown); return }
        status = .working
        defer { if session == self.session, status == .working { status = .idle } }

        let began = Date.now, changed = lastListed.map { $0.addingTimeInterval(-120) }
        let data = surroundings.data
        let messages = data.appendingPathComponent("sqlite/_production/\(account)/Core/Message", isDirectory: true)
        let resource = data.appendingPathComponent("ZaloPC/\(account)/ZaloDownloads/resource", isDirectory: true)
        let found = await Task.detached {
            (try? ZaloMedia.list(messages: messages, since: began.addingTimeInterval(-Self.shelf), changedSince: changed, account: account),
             ZaloMedia.downloads(resource))
        }.value
        guard current() else { return }
        guard let listed = found.0 else { status = .paused(.unreadable); log("cannot list"); return }
        lastListed = began
        store.add(listed.filter { allowed($0.conv) })

        for (item, _, _) in store.waiting() {
            guard current() else { return }
            guard allowed(item.conv) else { store.forgetWaiting(conv: item.conv); continue }
            guard let source = ZaloMedia.pick(item, from: found.1) ?? item.ids.lazy.compactMap({ self.localMedia.rescued(item.conv, $0, item.kind) }).first else { continue }
            do { try await keep(item, source, in: folder, store: store, session: session) } catch {
                guard current() else { return }
                switch error as? MediaFolder.Failure {
                case .missing, .refused, .noSpace, .notOurs: pause(error); return
                default:
                    store.mark(item, failed: Self.code(error))
                    log("\(item.kind.rawValue) failed \(Self.code(error))")
                }
            }
        }
        if session == self.session { counts = store.counts() }
    }

    /// Media the user opened, whatever its age: `file` is the copy it was opened from.
    func opened(_ conv: String, _ id: String, _ kind: LocalMedia.Kind, file: URL, name: String? = nil) async {
        guard let store, let account, store.isOn, !file.path.hasPrefix((folder?.path ?? "/") + "/"),
              allowed(conv), store.path(conv, id, kind) == nil else { return }
        let session = session
        let messages = surroundings.data.appendingPathComponent("sqlite/_production/\(account)/Core/Message", isDirectory: true)
        let item = await Task.detached { ZaloMedia.item(messages: messages, conv: conv, id: id, kind: kind, account: account) }.value
        guard let item, session == self.session, let folder = await openFolder(store, account), session == self.session else { return }
        do { try await keep(item, file, in: folder, store: store, session: session, document: name) } catch { log("\(kind.rawValue) failed \(Self.code(error))") }
    }

    private func keep(_ item: MediaItem, _ source: URL, in folder: MediaFolder, store: KeptMedia, session: UUID, document: String? = nil) async throws {
        let hash = folder.hash("\(item.conv)|\(item.msgId)|\(item.kind.rawValue)")
        let chatHash = folder.hash(item.conv)
        // Asked right before writing: the chat may have been hidden since.
        guard session == self.session, store.isOn, allowed(item.conv) else { return }
        let chat = store.chatFolder(item.conv, name: surroundings.chatName(item.conv) ?? "", hash: chatHash)
        let kept = try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: source)
            let head = try handle.read(upToCount: 16) ?? Data()
            try? handle.close()
            // Zalo's own names hold ids; a document's real one does not.
            let named = source.lastPathComponent.split(whereSeparator: { !$0.isNumber }).contains { $0.count >= 10 } ? nil : source.lastPathComponent
            let title = document ?? (item.kind == .file ? named : nil)
            let ext = MediaName.fileExtension(head: head, given: ((document ?? source.lastPathComponent) as NSString).pathExtension)
            // A server's error page is not a photo.
            switch item.kind {
            case .photo, .videoThumb: guard ["jpg", "jpeg", "png", "gif", "jxl", "webp", "heic"].contains(MediaName.fileExtension(head: head, given: "")) else { throw MediaFolder.Failure.sourceChanged }
            case .video: guard VideoPoster.isVideo(source) else { throw MediaFolder.Failure.sourceChanged }
            case .voice, .file: break
            }
            let name = MediaName.file(date: item.date, mine: item.mine, document: title, hash: hash, ext: ext)
            return try folder.keep(source, chat: chat, month: name.month, name: name.name, date: item.date)
        }.value
        guard session == self.session else { return }
        store.markKept(item, kept)
        for id in item.ids { localMedia.addKept(item.conv, id, item.kind, kept.path) }
        counts = store.counts()
    }

    /// Never a name, path or id.
    nonisolated private static func code(_ error: Error) -> String {
        switch error {
        case MediaFolder.Failure.io(let n): "io \(n)"
        case let failure as MediaFolder.Failure: "\(failure)"
        default: "\((error as NSError).domain) \((error as NSError).code)"
        }
    }

    private func log(_ line: String) { EngineLog.shared.write("media keeper: " + line) }
}
