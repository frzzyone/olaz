import Foundation

/// Keeps the account's media in the folder the user chose: finds new media messages, takes the file that is already on this
/// Mac, and copies it. Off until the user turns it on. See `openspec/changes/persistent-media`.
@MainActor
@Observable
final class MediaKeeper {
    enum Pause: String, CaseIterable { case folderMissing, otherFolder, refused, noSpace, hiddenUnknown, unreadable, damaged, noDownloader }
    enum Status: Equatable { case off, idle, working, paused(Pause) }
    /// What asking Zalo's client for an item came to.
    enum Fetched: Equatable, Sendable {
        case file(URL, name: String?), expired, offline, pushedBack(String), notWorking, unavailable(String)

        /// The answer of `resolveMedia` / `mediaLink`. A reason goes to the log, so only known ones pass.
        init(json: [String: Any]?) {
            guard let json, let state = json["state"] as? String else { self = .notWorking; return }
            let raw = json["reason"] as? String ?? ""
            let known = ["message", "kind", "no-source", "no-path", "pcloud", "timeout", "error", "gone", "dns", "e2ee", "other"].contains(raw)
                || (raw.hasPrefix("http-") && raw.count == 8 && raw.dropFirst(5).allSatisfy { $0.isASCII && $0.isNumber })
            switch (state, raw) {
            case ("ok", _): self = (json["path"] as? String).flatMap { $0.hasPrefix("/") ? .file(URL(fileURLWithPath: $0), name: nil) : nil } ?? .unavailable("no-path")
            case ("expired", _): self = .expired
            case (_, "offline"): self = .offline
            case (_, "modules"), (_, "not-ready"): self = .notWorking
            case (_, "http-401"), (_, "http-403"), (_, "http-429"): self = .pushedBack(raw)
            default: self = .unavailable(known ? raw : "other")
            }
        }
    }
    /// Copying many files: rescued ones into the folder, or the folder's to another one.
    struct Copy: Equatable { var done = 0, total = 0, failed = 0, unlinked = 0 }
    enum CopyProblem: Equatable, CaseIterable { case missing, notOurs, notEmpty, noSpace, refused, incomplete }

    /// What the keeper needs to know of the app, asked each time.
    struct Surroundings {
        /// Nil while the hidden list is unknown.
        var isHidden: (String) -> Bool?
        var chatName: (String) -> String?
        var data: URL = ZaloPlatform.defaultUserData
        /// A call or a phone sync runs.
        var isBusy: () -> Bool = { false }
        var fetch: (MediaItem) async -> Fetched = { _ in .notWorking }
        var now: () -> Date = { .now }
        var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    }

    private(set) var status = Status.off
    private(set) var counts = KeptMedia.Counts()
    private(set) var folder: URL?
    private(set) var copying: Copy?
    private(set) var lastCopy: Copy?
    private(set) var copyProblem: CopyProblem?
    /// Paused counts as on: it goes on by itself.
    var isOn: Bool { store?.isOn ?? false }

    nonisolated static let shelf: TimeInterval = 14 * 86400
    /// Guesses until seen live: Zalo's client gets this long to download an item itself; pauses between fetches; fetches a day.
    static let grace: TimeInterval = 300, pauses = 3.0...8.0, dailyLimit = 300

    @ObservationIgnored private let localMedia: LocalMedia
    @ObservationIgnored private let directory: URL
    @ObservationIgnored var surroundings = Surroundings(isHidden: { _ in nil }, chatName: { _ in nil })
    @ObservationIgnored private var account: String?
    private var store: KeptMedia?
    @ObservationIgnored private var cancelled = false
    /// A change of folder is under way: what is kept meanwhile would be linked into the wrong folder.
    @ObservationIgnored private var changing = false
    @ObservationIgnored var freeSpace: @Sendable (URL) -> Int64 = { url in
        var info = statfs(), place = url
        while statfs(place.path, &info) != 0, place.path != "/" { place.deleteLastPathComponent() }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }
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
        (copying, lastCopy, copyProblem) = (nil, nil, nil)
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

    /// A chat's folder is named once: rounds wait for the name rather than name it by its hash for good.
    private func named(_ conv: String, _ store: KeptMedia) -> Bool { surroundings.chatName(conv) != nil || store.hasChatFolder(conv) }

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
        for conv in store.unsettledChats() where surroundings.isHidden(conv) == true { store.forgetWaiting(conv: conv) }

        let now = surroundings.now(), began = Date.now, changed = lastListed.map { $0.addingTimeInterval(-120) }
        let data = surroundings.data
        let messages = data.appendingPathComponent("sqlite/_production/\(account)/Core/Message", isDirectory: true)
        let resource = data.appendingPathComponent("ZaloPC/\(account)/ZaloDownloads/resource", isDirectory: true)
        let found = await Task.detached {
            (try? ZaloMedia.list(messages: messages, since: now.addingTimeInterval(-Self.shelf), changedSince: changed, account: account),
             ZaloMedia.downloads(resource))
        }.value
        guard current() else { return }
        guard let listed = found.0 else { status = .paused(.unreadable); log("cannot list"); return }
        lastListed = began
        store.add(listed.filter { allowed($0.conv) }, now: now)

        for (item, _, _) in store.waiting() {
            guard current() else { return }
            guard allowed(item.conv) else { store.forgetWaiting(conv: item.conv); continue }
            guard named(item.conv, store) else { continue }
            guard let source = ZaloMedia.pick(item, from: found.1) ?? item.ids.lazy.compactMap({ self.localMedia.rescued(item.conv, $0, item.kind) }).first else { continue }
            do {
                if let kept = try await keep(item, source, in: folder, store: store, session: session) { show([(item, kept)]) }
            } catch {
                guard current() else { return }
                switch error as? MediaFolder.Failure {
                case .missing, .refused, .noSpace, .notOurs: pause(error); return
                default:
                    store.mark(item, failed: Self.code(error), now: surroundings.now())
                    log("\(item.kind.rawValue) failed \(Self.code(error))")
                }
            }
        }
        await fetchMissing(in: folder, store: store, session: session, current)
        if session == self.session { counts = store.counts() }
    }

    /// Asks Zalo's client for what it did not download itself: one item at a time, with pauses, and not when anything else
    /// needs the connection or the folder.
    private func fetchMissing(in folder: MediaFolder, store: KeptMedia, session: UUID, _ current: () -> Bool) async {
        var first = true
        for item in store.due(now: surroundings.now(), grace: Self.grace) {
            func may() -> Bool {
                current() && copying == nil && !surroundings.isBusy() && surroundings.now() >= store.pausedUntil
                    && store.fetches(now: surroundings.now()) < Self.dailyLimit
            }
            guard may() else { return }
            guard allowed(item.conv), named(item.conv, store) else { continue }
            if !first {
                await surroundings.sleep(.random(in: Self.pauses))
                guard may() else { return }
                guard allowed(item.conv) else { continue }
            }
            first = false
            store.countFetch(now: surroundings.now())
            let answer = await surroundings.fetch(item)
            guard current() else { return }
            switch answer {
            case .file(let file, let name):
                store.fetchWorked()
                do {
                    if let kept = try await keep(item, file, in: folder, store: store, session: session, document: name) { show([(item, kept)]) }
                } catch {
                    guard current() else { return }
                    if Self.problem(error) != nil { pause(error); return }
                    store.mark(item, failed: Self.code(error), now: surroundings.now())
                    log("fetched \(item.kind.rawValue) failed \(Self.code(error))")
                }
            case .expired:
                store.mark(item, expired: "expired")
                log("fetch \(item.kind.rawValue) expired")
            case .offline: return
            case .notWorking:
                status = .paused(.noDownloader)
                log("no downloader")
                return
            case .pushedBack(let reason):
                store.pushedBack(now: surroundings.now())
                log("fetch \(item.kind.rawValue) \(reason): pausing")
                return
            case .unavailable(let reason):
                store.mark(item, failed: reason, now: surroundings.now())
                log("fetch \(item.kind.rawValue) \(reason)")
            }
        }
    }

    /// Media the user opened, whatever its age: `file` is the copy it was opened from.
    func opened(_ conv: String, _ id: String, _ kind: LocalMedia.Kind, file: URL, name: String? = nil) async {
        guard let store, let account, store.isOn, copying == nil, !file.path.hasPrefix((folder?.path ?? "/") + "/"),
              allowed(conv), store.path(conv, id, kind) == nil else { return }
        let session = session
        let messages = surroundings.data.appendingPathComponent("sqlite/_production/\(account)/Core/Message", isDirectory: true)
        let item = await Task.detached { ZaloMedia.item(messages: messages, conv: conv, id: id, kind: kind, account: account) }.value
        guard let item, session == self.session, let folder = await openFolder(store, account), session == self.session else { return }
        do {
            if let kept = try await keep(item, file, in: folder, store: store, session: session, document: name) { show([(item, kept)]) }
        } catch { log("\(kind.rawValue) failed \(Self.code(error))") }
    }

    private func keep(_ item: MediaItem, _ source: URL, in folder: MediaFolder, store: KeptMedia, session: UUID, document: String? = nil) async throws -> MediaFolder.Kept? {
        let hash = folder.hash("\(item.conv)|\(item.msgId)|\(item.kind.rawValue)")
        let chatHash = folder.hash(item.conv)
        // Asked right before writing: the chat may have been hidden since.
        guard session == self.session, store.isOn, allowed(item.conv) else { return nil }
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
        guard session == self.session, !changing, store.folder?.id == folder.marker.id else { return nil }
        store.markKept(item, kept)
        return kept
    }

    private func show(_ new: [(item: MediaItem, kept: MediaFolder.Kept)]) {
        guard let store, !new.isEmpty else { return }
        localMedia.addKept(new.flatMap { entry in entry.item.ids.map { (entry.item.conv, $0, entry.item.kind, entry.kept.path) } })
        counts = store.counts()
    }

    // MARK: Copying many

    func cancelCopy() { cancelled = true }

    /// Rescued files that are not in the folder yet; chats that are hidden now are not counted.
    func rescuedLeft() -> Int {
        guard let store, store.isOn else { return 0 }
        return localMedia.rescuedFiles(without: store.paths()).filter { allowed($0.conv) }.count
    }

    /// Copies what was rescued into the folder. The originals stay; what is there already is not copied again.
    func bringIn() async {
        guard let store, let account, store.isOn, copying == nil else { return }
        await copyMany(session: session) { [self] current in
            guard let folder = await openFolder(store, account), current() else { copyProblem = copyProblem ?? .missing; return }
            let kept = store.paths()
            let files = localMedia.rescuedFiles(without: kept).filter { allowed($0.conv) }.sorted { ($0.conv, $0.url.path) < ($1.conv, $1.url.path) }
            let root = localMedia.rescuedRoot, linked = localMedia.rescuedPathCount
            let urls = Set(files.map(\.url))
            let (bytes, all) = await Task.detached { (Self.size(urls), root.map(Self.fileCount) ?? 0) }.value
            guard current() else { return }
            copying = Copy(total: files.count, unlinked: max(0, all - linked))
            guard files.isEmpty || freeSpace(folder.url) - bytes >= MediaFolder.reserve else { copyProblem = .noSpace; return }
            let messages = surroundings.data.appendingPathComponent("sqlite/_production/\(account)/Core/Message", isDirectory: true)
            var known: (conv: String, items: [String: MediaItem]) = ("", [:])
            var new: [(item: MediaItem, kept: MediaFolder.Kept)] = []
            defer { if current() { show(new) } }
            for file in files {
                guard current() else { return }
                if known.conv != file.conv { known = (file.conv, await Task.detached { ZaloMedia.all(messages: messages, conv: file.conv, account: account) }.value) }
                let kind = file.kind == .videoThumb ? LocalMedia.Kind.video : file.kind
                var item = file.ids.lazy.compactMap { known.items[$0 + "|" + kind.rawValue] }.first
                    // Its message was deleted since: arranged by the file's own date.
                    ?? MediaItem(conv: file.conv, msgId: file.ids[0], cliMsgId: file.ids.count > 1 ? file.ids[1] : "", kind: kind,
                                 date: (try? FileManager.default.attributesOfItem(atPath: file.url.path))?[.modificationDate] as? Date ?? .now, mine: false)
                item.kind = file.kind
                item.formerIds = file.ids
                do {
                    if let kept = try await keep(item, file.url, in: folder, store: store, session: session) { new.append((item, kept)); copying?.done += 1 }
                } catch {
                    guard current() else { return }
                    if let problem = Self.problem(error) { copyProblem = problem; return }
                    copying?.failed += 1
                    log("rescued \(file.kind.rawValue) failed \(Self.code(error))")
                }
                if new.count >= 200 { show(new); new = [] }
            }
        }
    }

    /// Whether `url` is the folder in use, moved there by the user: then it is only switched to (`turnOn`).
    func isSameFolder(_ url: URL) async -> Bool {
        guard let account, let store, let chosen = store.folder else { return false }
        return await Task.detached { (try? MediaFolder.open(at: url, account: account, id: chosen.id)) != nil }.value
    }

    /// Copies everything to another folder and then uses that one. Until then, and if it fails, the old one stays in use; it
    /// is left as it is in any case.
    func change(to url: URL) async {
        guard let store, let account, copying == nil, let chosen = store.folder else { return }
        copyProblem = nil
        changing = true
        defer { changing = false }
        let paths = Set(store.paths().values)
        guard !paths.isEmpty else {
            do { try await turnOn(folder: url) } catch { copyProblem = Self.problem(error) ?? .refused }
            return
        }
        await copyMany(session: session) { [self] current in
            let old: MediaFolder
            do { old = try await Task.detached { try MediaFolder.open(at: URL(fileURLWithPath: chosen.path, isDirectory: true), account: account, id: chosen.id) }.value } catch {
                copyProblem = Self.problem(error) ?? .refused
                return
            }
            let root = old.url.resolvingSymlinksInPath()
            guard !(url.resolvingSymlinksInPath().path + "/").hasPrefix(root.path + "/") else { copyProblem = .notOurs; return }
            let files = paths.sorted().map { ($0, root.appendingPathComponent($0)) }
            let bytes = await Task.detached { Self.size(Set(files.map(\.1))) }.value
            guard current() else { return }
            // Before anything is made there.
            guard freeSpace(url) - bytes >= MediaFolder.reserve else { copyProblem = .noSpace; return }
            let new: MediaFolder
            do { new = try await Task.detached { try MediaFolder.create(at: url, account: account) }.value } catch {
                copyProblem = Self.problem(error) ?? .refused
                return
            }
            guard current() else { return }
            copying = Copy(total: files.count)
            var moved: [String: String] = [:]
            for (path, source) in files {
                guard current() else { return }
                do {
                    let kept = try await Task.detached(priority: .utility) { try Self.copy(path, source, root: root, to: new) }.value
                    if let kept { moved[path] = kept.path; copying?.done += 1 }
                } catch {
                    guard current() else { return }
                    if let problem = Self.problem(error) { copyProblem = problem; return }
                    copying?.failed += 1
                    log("copy failed \(Self.code(error))")
                }
            }
            guard current() else { return }
            guard copying?.failed == 0 else { copyProblem = .incomplete; return }
            store.switchFolder(to: .init(path: url.path, id: new.marker.id), moved: moved)
            folder = url
            if store.isOn { status = .idle }
            showKept()
        }
    }

    /// Nil for a file the user has deleted from the folder.
    nonisolated private static func copy(_ path: String, _ source: URL, root: URL, to folder: MediaFolder) throws -> MediaFolder.Kept? {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { if errno == ENOENT { return nil }; throw MediaFolder.Failure.io(errno) }
        let parts = path.components(separatedBy: "/")
        guard parts.count == 3, LocalMedia.isInside(source, root: root.path) || isInside(source, root) else { throw MediaFolder.Failure.linked }
        return try folder.keep(source, chat: parts[0], month: parts[1], name: parts[2], date: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
    }

    /// With the root's own links resolved the way the kernel does (`/var` is one).
    nonisolated private static func isInside(_ url: URL, _ root: URL) -> Bool {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(root.path, &buffer) != nil else { return false }
        return LocalMedia.isInside(url, root: String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    private func copyMany(session: UUID, _ work: @MainActor (_ current: @escaping @MainActor () -> Bool) async -> Void) async {
        (cancelled, copyProblem, lastCopy, copying) = (false, nil, nil, Copy())
        // A round that is under way ends first.
        while running { try? await Task.sleep(for: .milliseconds(20)) }
        guard session == self.session else { return }
        running = true
        await work { session == self.session && !self.cancelled && !Task.isCancelled }
        running = false
        guard session == self.session else { return }
        // A move that was refused says why on screen only as long as Settings shows it.
        log("copied \(copying?.done ?? 0) of \(copying?.total ?? 0), \(copying?.failed ?? 0) failed\(copyProblem.map { ", stopped: \($0)" } ?? "")")
        lastCopy = copying
        copying = nil
        if let store { counts = store.counts() }
    }

    nonisolated private static func size(_ files: Set<URL>) -> Int64 {
        files.reduce(0) { sum, url in
            var info = stat()
            return lstat(url.path, &info) == 0 ? sum + Int64(info.st_size) : sum
        }
    }

    nonisolated private static func fileCount(_ root: URL) -> Int {
        var count = 0
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        while let file = files?.nextObject() as? URL { if (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { count += 1 } }
        return count
    }

    /// What ends a copy; nil for what concerns one file only.
    nonisolated private static func problem(_ error: any Error) -> CopyProblem? {
        switch error as? MediaFolder.Failure {
        case .missing: .missing
        case .notOurs: .notOurs
        case .notEmpty: .notEmpty
        case .noSpace: .noSpace
        case .refused: .refused
        default: nil
        }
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
