import CryptoKit
import Foundation

/// Names in the media folder. They come from other people (chat and document names), so every one is made safe here.
enum MediaName {
    static let maxBytes = 200

    /// One path component: NFC, no separators or control characters, no leading dot, at most `limit` bytes. Empty when nothing is left.
    static func safe(_ raw: String, limit: Int = maxBytes) -> String {
        let mapped = raw.precomposedStringWithCanonicalMapping.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return "_"
            default: return "/\\:*?\"<>|".unicodeScalars.contains(scalar) ? "_" : Character(scalar)
            }
        }
        var name = trimmed(String(mapped))
        while name.utf8.count > limit { name.removeLast() }
        return trimmed(name)
    }

    /// Spaces and dots at either end hide a file or are dropped by other systems.
    private static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: CharacterSet(charactersIn: " .\u{A0}\t")) }

    /// A chat's folder: its name, with a hash when the name is empty or `taken` (compared as the volume may compare them).
    static func chatFolder(_ name: String, hash: String, taken: Set<String>) -> String {
        let base = safe(name, limit: 120)
        let folded = Set(taken.map(fold))
        if !base.isEmpty, !folded.contains(fold(base)) { return base }
        return base.isEmpty ? hash : "\(base) (\(hash))"
    }

    static func fold(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    /// `2026-11-30 18.40.05 <me|them>[ document name] <hash>.<ext>` and its month. Gregorian, so the names sort everywhere.
    static func file(date: Date, mine: Bool, document: String?, hash: String, ext: String, timeZone: TimeZone = .current) -> (month: String, name: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ v: Int?) -> String { let v = v ?? 0; return (v < 10 ? "0" : "") + String(v) }
        let month = "\(String(c.year ?? 0))-\(two(c.month))"
        let title = document.map { safe(($0 as NSString).deletingPathExtension, limit: 110) } ?? ""
        let stem = "\(month)-\(two(c.day)) \(two(c.hour)).\(two(c.minute)).\(two(c.second)) \(mine ? "me" : "them")" + (title.isEmpty ? "" : " " + title) + " " + hash
        return (month, ext.isEmpty ? stem : stem + "." + ext)
    }

    /// The extension that fits the content where that is certain (Zalo stores JPEG XL as .jpg), else the given one if it is harmless.
    static func fileExtension(head: Data, given: String) -> String {
        let h = [UInt8](head.prefix(16))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool { h.count >= offset + bytes.count && Array(h[offset..<offset + bytes.count]) == bytes }
        let given = given.lowercased()
        if starts([0xFF, 0xD8, 0xFF]) { return given == "jpeg" ? given : "jpg" }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if starts(Array("GIF8".utf8)) { return "gif" }
        if starts([0xFF, 0x0A]) || starts([0, 0, 0, 0x0C] + Array("JXL ".utf8)) { return "jxl" }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "webp" }
        if starts(Array("ftyp".utf8), at: 4) {
            let brand = String(decoding: h[8..<min(12, h.count)], as: UTF8.self)
            if ["heic", "heix", "mif1", "msf1", "hevc"].contains(brand) { return "heic" }
            if brand == "M4A " { return "m4a" }
            if ["mp4", "mov", "m4v", "3gp", "m4a", "aac"].contains(given) { return given }
            return brand == "qt  " ? "mov" : "mp4"
        }
        return given.count <= 10 && given.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) ? given : ""
    }
}

/// The user's media folder. Files are only ever added, through descriptors opened from the folder itself, so that neither a
/// name nor a link inside can lead a write out of it. See `openspec/changes/persistent-media`.
final class MediaFolder: @unchecked Sendable {
    struct Marker: Codable, Equatable {
        var version = 1
        var id: String
        var account: String
        var key: String
    }

    enum Failure: Error, Equatable {
        case missing, notOurs, notEmpty, refused, noSpace, linked, badName, offloaded, sourceChanged
        case io(Int32)
    }

    static let markerName = ".olaz-media.json"
    static let reserve: Int64 = 5 << 30

    let url: URL
    let marker: Marker
    private let root: Int32
    private let key: SymmetricKey
    private let freeSpace: @Sendable (Int32) -> Int64
    /// Tests: a volume without clones or exclusive renames, and a stop between two steps.
    struct Faults: Sendable {
        var noClone = false
        var noExclusiveRename = false
        var noLink = false
        var afterStep: (@Sendable (String) throws -> Void)?
        /// Treat every file as one whose data the cloud app has removed from the Mac.
        var dataless = false
    }
    private let faults: Faults

    deinit { close(root) }

    private init(url: URL, marker: Marker, root: Int32, freeSpace: @escaping @Sendable (Int32) -> Int64, faults: Faults) {
        self.url = url
        self.marker = marker
        self.root = root
        self.freeSpace = freeSpace
        self.faults = faults
        key = SymmetricKey(data: Data(base64Encoded: marker.key) ?? Data())
    }

    static func accountTag(_ account: String, key: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(account.utf8), using: SymmetricKey(data: Data(base64Encoded: key) ?? Data()))
        return Data(code).base64EncodedString()
    }

    /// Makes `url` the account's media folder. Only here may a folder be created, and only an empty one is taken.
    static func create(at url: URL, account: String) throws -> MediaFolder {
        if mkdir(url.path, 0o755) != 0, errno != EEXIST { throw failure(errno) }
        let fd = try openRoot(url)
        defer { close(fd) }
        if (try? readMarker(fd)) != nil { return try open(at: url, account: account) }
        guard try entries(fd).allSatisfy({ $0 == ".DS_Store" || $0 == ".localized" || $0 == "Icon\r" }) else { throw Failure.notEmpty }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
        let marker = Marker(id: UUID().uuidString, account: accountTag(account, key: key), key: key)
        let out = openat(fd, markerName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard out >= 0 else { throw failure(errno) }
        defer { close(out) }
        try writeAll(out, try JSONEncoder().encode(marker))
        guard fsync(out) == 0 else { throw failure(errno) }
        return try open(at: url, account: account)
    }

    /// Opens an existing media folder of this account (and, when known, exactly the one with `id`).
    static func open(at url: URL, account: String, id: String? = nil, faults: Faults = Faults(),
                     freeSpace: @escaping @Sendable (Int32) -> Int64 = MediaFolder.available) throws -> MediaFolder {
        let fd = try openRoot(url)
        do {
            let marker = try readMarker(fd)
            guard marker.version == 1, id == nil || marker.id == id, Data(base64Encoded: marker.key)?.count == 32,
                  marker.account == accountTag(account, key: marker.key) else { throw Failure.notOurs }
            return MediaFolder(url: url, marker: marker, root: fd, freeSpace: freeSpace, faults: faults)
        } catch { close(fd); throw error }
    }

    /// Whether the folder is still at its path: not unmounted, replaced or renamed since it was opened.
    var isInPlace: Bool {
        var here = stat(), there = stat()
        return fstat(root, &here) == 0 && stat(url.path, &there) == 0 && here.st_dev == there.st_dev && here.st_ino == there.st_ino
    }

    /// Short and keyed: the same item has the same one in this folder, and it shows no id.
    func hash(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key).prefix(5).map { String(format: "%02x", $0) }.joined()
    }

    struct Kept: Equatable, Sendable {
        var path: String
        var size: Int64
        var sha256: String
    }

    /// Copies `source` to `<chat>/<month>/<name>`. The final name appears only when the copy is complete and equals the source;
    /// nothing that is there is replaced. A file with the same content under that name is taken as this one.
    func keep(_ source: URL, chat: String, month: String, name: String, date: Date) throws -> Kept {
        guard isInPlace else { throw Failure.missing }
        for part in [chat, month, name] { guard part == MediaName.safe(part, limit: 255), !part.isEmpty else { throw Failure.badName } }
        let input = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard input >= 0 else { throw errno == ELOOP ? Failure.linked : Failure.io(errno) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw Failure.io(EINVAL) }
        guard !isDataless(info) else { throw Failure.offloaded }
        guard freeSpace(root) - Int64(info.st_size) >= Self.reserve else { throw Failure.noSpace }

        let chatFD = try directory(chat, in: root)
        defer { close(chatFD) }
        let monthFD = try directory(month, in: chatFD)
        defer { close(monthFD) }

        let part = "." + UUID().uuidString + ".part"
        defer { unlinkat(monthFD, part, 0) }        // gone already once it was renamed
        let sha = try copy(input, size: info.st_size, to: part, in: monthFD)
        try faults.afterStep?("copied")
        try finish(part, in: monthFD, date: date)
        try faults.afterStep?("finished")

        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for n in 1...99 {
            let candidate = n == 1 ? name : "\(stem) (\(n))" + (ext.isEmpty ? "" : "." + ext)
            if try place(part, as: candidate, in: monthFD) {
                try faults.afterStep?("placed")
                fsync(monthFD)
                return Kept(path: "\(chat)/\(month)/\(candidate)", size: info.st_size, sha256: sha)
            }
            switch try compare(candidate, in: monthFD, size: info.st_size, sha: sha) {
            case .same: return Kept(path: "\(chat)/\(month)/\(candidate)", size: info.st_size, sha256: sha)
            case .different: continue
            }
        }
        throw Failure.io(EEXIST)
    }

    /// Removes what a crash left behind: only names this class makes, only in this folder, never through a link.
    func removeLeftovers() {
        guard isInPlace else { return }
        for chat in (try? Self.entries(root)) ?? [] {
            guard let chatFD = try? existingDirectory(chat, in: root) else { continue }
            defer { close(chatFD) }
            for month in (try? Self.entries(chatFD)) ?? [] {
                guard let monthFD = try? existingDirectory(month, in: chatFD) else { continue }
                defer { close(monthFD) }
                for name in (try? Self.entries(monthFD)) ?? [] where Self.isPart(name) { unlinkat(monthFD, name, 0) }
            }
        }
    }

    static func isPart(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(".part") && UUID(uuidString: String(name.dropFirst().dropLast(5))) != nil
    }

    // MARK: Steps

    private func copy(_ input: Int32, size: off_t, to name: String, in directory: Int32) throws -> String {
        let sourceSHA = try Self.digest(input, size: size)
        if faults.noClone || fclonefileat(input, directory, name, 0) != 0 {
            let out = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard out >= 0 else { throw Self.failure(errno) }
            defer { close(out) }
            try Self.copyBytes(input, size: size, to: out)
        }
        try faults.afterStep?("unverified " + name)
        let out = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard out >= 0 else { throw Self.failure(errno) }
        defer { close(out) }
        guard try Self.digest(out, size: size) == sourceSHA else { throw Failure.sourceChanged }
        return sourceSHA
    }

    private func finish(_ name: String, in directory: Int32, date: Date) throws {
        guard fchmodat(directory, name, 0o644, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.failure(errno) }
        let fd = openat(directory, name, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure(errno) }
        defer { close(fd) }
        try finish(fd, date: date)
    }

    /// Other people sent it: macOS treats it as a download. Dated like its message.
    private func finish(_ fd: Int32, date: Date) throws {
        let quarantine = Array("0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));Olaz;".utf8)
        guard fsetxattr(fd, "com.apple.quarantine", quarantine, quarantine.count, 0, 0) == 0 || errno == ENOTSUP else { throw Self.failure(errno) }
        let seconds = date.timeIntervalSince1970
        var times = [timespec](repeating: timespec(tv_sec: Int(seconds.rounded(.down)), tv_nsec: 0), count: 2)
        futimens(fd, &times)
        guard fsync(fd) == 0 else { throw Self.failure(errno) }
    }

    /// False when the name is taken. The final name only ever gets the finished, checked file, so a crash leaves no part of one.
    private func place(_ part: String, as name: String, in directory: Int32) throws -> Bool {
        if !faults.noExclusiveRename {
            if renameatx_np(directory, part, directory, name, UInt32(RENAME_EXCL)) == 0 { return true }
            if errno == EEXIST { return false }
            guard errno == ENOTSUP || errno == EINVAL else { throw Self.failure(errno) }
        }
        try faults.afterStep?("exclusive")
        // No exclusive rename here: a hard link is as exclusive (the part goes with `keep`'s cleanup).
        if !faults.noLink {
            if linkat(directory, part, directory, name, 0) == 0 { return true }
            if errno == EEXIST { return false }
        }
        // ponytail: neither (FAT, some network volumes): checked, then renamed. Only a writer of this very name, which holds the
        // item's keyed hash, could take it in between; a lock file per folder if two writers ever share one.
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return false }
        guard errno == ENOENT else { throw Self.failure(errno) }
        guard renameat(directory, part, directory, name) == 0 else { throw Self.failure(errno) }
        return true
    }

    private func isDataless(_ info: stat) -> Bool { faults.dataless || info.st_flags & UInt32(SF_DATALESS) != 0 }

    private enum Comparison { case same, different }

    private func compare(_ name: String, in directory: Int32, size: off_t, sha: String) throws -> Comparison {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .different }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == size else { return .different }
        // Not fetched back from the cloud to compare. The name holds the item's own hash, so with the same size it is this item.
        if isDataless(info) { return .same }
        return (try? Self.digest(fd, size: size)) == sha ? .same : .different
    }

    private func directory(_ name: String, in parent: Int32) throws -> Int32 {
        if mkdirat(parent, name, 0o755) != 0, errno != EEXIST { throw Self.failure(errno) }
        return try existingDirectory(name, in: parent)
    }

    private func existingDirectory(_ name: String, in parent: Int32) throws -> Int32 {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ELOOP || errno == ENOTDIR ? Failure.linked : Self.failure(errno) }
        return fd
    }

    // MARK: Descriptors

    private static func openRoot(_ url: URL) throws -> Int32 {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw failure(errno) }
        return fd
    }

    private static func readMarker(_ root: Int32) throws -> Marker {
        let fd = openat(root, markerName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ENOENT ? Failure.notOurs : failure(errno) }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buffer, buffer.count)
        guard n > 0, let marker = try? JSONDecoder().decode(Marker.self, from: Data(buffer[0..<n])) else { throw Failure.notOurs }
        return marker
    }

    private static func entries(_ fd: Int32) throws -> [String] {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0, let dir = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw failure(errno) }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    static func available(_ fd: Int32) -> Int64 {
        var info = statfs()
        return fstatfs(fd, &info) == 0 ? Int64(info.f_bavail) * Int64(info.f_bsize) : 0
    }

    private static func failure(_ code: Int32) -> Failure {
        switch code {
        case ENOENT, ENOTDIR, ENXIO, ESTALE: .missing
        case EPERM, EACCES, EROFS: .refused
        case ENOSPC, EDQUOT: .noSpace
        case ELOOP: .linked
        default: .io(code)
        }
    }

    private static func digest(_ fd: Int32, size: off_t) throws -> String {
        var hasher = SHA256(), offset: off_t = 0
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while offset < size {
            let n = pread(fd, &buffer, Int(min(off_t(buffer.count), size - offset)), offset)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw n == 0 ? Failure.sourceChanged : failure(errno) }
            hasher.update(data: buffer[0..<n])
            offset += off_t(n)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size == size else { throw Failure.sourceChanged }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func copyBytes(_ input: Int32, size: off_t, to output: Int32) throws {
        var offset: off_t = 0
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while offset < size {
            let n = pread(input, &buffer, Int(min(off_t(buffer.count), size - offset)), offset)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw n == 0 ? Failure.sourceChanged : failure(errno) }
            try writeAll(output, Data(buffer[0..<n]))
            offset += off_t(n)
        }
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var done = 0
            while done < raw.count {
                let n = write(fd, raw.baseAddress! + done, raw.count - done)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw failure(errno) }
                done += n
            }
        }
    }
}
