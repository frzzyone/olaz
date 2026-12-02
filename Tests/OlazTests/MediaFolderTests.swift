import Foundation
import Synchronization
import Testing
@testable import Olaz

struct MediaNameTests {
    @Test(arguments: [("a/b", "a_b"), ("../../etc", "_.._etc"), ("..", ""), (".hidden", "hidden"), ("a\u{0}b\nc", "a_b_c"), ("x\u{202E}gpj.exe", "x_gpj.exe"),
                      ("  . a .  ", "a"), ("Cafe\u{301}", "Café"), ("C:\\x", "C__x"), ("\u{E000}", "_"), ("", "")])
    func madeSafe(_ c: (String, String)) { #expect(MediaName.safe(c.0) == c.1) }

    @Test func longNamesAreCutOnCharacters() {
        for raw in [String(repeating: "ă", count: 500), String(repeating: "👨‍👩‍👧‍👦", count: 60), String(repeating: "a", count: 500)] {
            let name = MediaName.safe(raw)
            #expect(name.utf8.count <= 200 && !name.isEmpty && name == MediaName.safe(name))
        }
    }

    @Test func chatsWithEqualNamesGetTheirOwnFolders() {
        #expect(MediaName.chatFolder("Gia đình", hash: "aa", taken: []) == "Gia đình")
        #expect(MediaName.chatFolder("Gia đình", hash: "aa", taken: ["Gia đình"]) == "Gia đình (aa)")
        #expect(MediaName.chatFolder("GIA ĐÌNH", hash: "aa", taken: ["Gia đình"]) == "GIA ĐÌNH (aa)")
        #expect(MediaName.chatFolder("Cafe\u{301}", hash: "aa", taken: ["Café"]) == "Café (aa)")
        #expect(MediaName.chatFolder("...", hash: "aa", taken: []) == "aa")
    }

    @Test func fileNamesHoldDateSideAndDocument() {
        let utc = TimeZone(identifier: "UTC")!, date = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(MediaName.file(date: date, mine: false, document: nil, hash: "0a", ext: "jpg", timeZone: utc) == ("2023-11", "2023-11-14 22.13.20 them 0a.jpg"))
        #expect(MediaName.file(date: date, mine: true, document: "Báo cáo: quý 1/2.pdf", hash: "0a", ext: "pdf", timeZone: utc).name == "2023-11-14 22.13.20 me Báo cáo_ quý 1_2 0a.pdf")
        let long = MediaName.file(date: date, mine: true, document: String(repeating: "ă", count: 400) + ".docx", hash: "0a", ext: "docx", timeZone: utc).name
        #expect(long.utf8.count <= 200 && long.hasSuffix(" 0a.docx"))
        #expect(MediaName.file(date: date, mine: true, document: ".pdf", hash: "0a", ext: "", timeZone: utc).name == "2023-11-14 22.13.20 me pdf 0a")
    }

    @Test(arguments: [("ffd8ffe0", "jxl", "jpg"), ("ff0a0000", "jpg", "jxl"), ("0000000c4a584c20", "jpg", "jxl"), ("89504e47", "jpg", "png"),
                      ("0000001866747970717420", "bin", "mp4"), ("000000186674797068656963", "jpg", "heic"), ("00000018667479706d703432", "mov", "mov"),
                      ("25504446", "pdf", "pdf"), ("25504446", "p/df", ""), ("00", "JPG", "jpg"), ("", "toolongextension", "")])
    func extensionFitsTheContent(_ c: (String, String, String)) {
        var data = Data(), hex = Substring(c.0)
        while hex.count >= 2 { data.append(UInt8(hex.prefix(2), radix: 16)!); hex = hex.dropFirst(2) }
        #expect(MediaName.fileExtension(head: data, given: c.1) == c.2)
    }
}

@Suite(.serialized)
struct MediaFolderTests {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("olaz-mf-\(UUID())")
    var place: URL { base.appendingPathComponent("Zalo") }
    let date = Date(timeIntervalSince1970: 1_700_000_000)

    init() throws { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }

    private func source(_ bytes: Int = 3000, _ name: String = "src") throws -> URL {
        let url = base.appendingPathComponent(name)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ bytes) }).write(to: url)
        return url
    }

    private func files() -> [String] {
        (FileManager.default.enumerator(atPath: place.path)?.allObjects as? [String] ?? []).filter {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: place.appendingPathComponent($0).path, isDirectory: &dir) && !dir.boolValue && $0 != MediaFolder.markerName
        }.sorted()
    }

    private func folder(_ faults: MediaFolder.Faults = .init()) throws -> MediaFolder {
        _ = try MediaFolder.create(at: place, account: "1")
        return try MediaFolder.open(at: place, account: "1", faults: faults, freeSpace: { _ in 100 << 30 })
    }

    @Test func keepsAnExactDatedQuarantinedCopy() throws {
        let src = try source(), kept = try folder().keep(src, chat: "Gia đình", month: "2023-11", name: "a.jpg", date: date)
        let out = place.appendingPathComponent(kept.path)
        #expect(kept.path == "Gia đình/2023-11/a.jpg" && kept.size == 3000)
        #expect(try Data(contentsOf: out) == Data(contentsOf: src))
        #expect(try FileManager.default.attributesOfItem(atPath: out.path)[.modificationDate] as? Date == date)
        #expect(getxattr(out.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        #expect(files() == ["Gia đình/2023-11/a.jpg"])
    }

    @Test(arguments: [MediaFolder.Faults(), .init(noClone: true), .init(noExclusiveRename: true), .init(noClone: true, noExclusiveRename: true),
                      .init(noExclusiveRename: true, noLink: true)])
    func neverReplacesAndNeverDuplicates(_ faults: MediaFolder.Faults) throws {
        let f = try folder(faults), one = try source(3000, "one"), two = try source(3001, "two"), same = try source(3000, "same")
        let a = try f.keep(one, chat: "c", month: "2023-11", name: "a.jpg", date: date)
        let b = try f.keep(two, chat: "c", month: "2023-11", name: "a.jpg", date: date)
        #expect(a.path == "c/2023-11/a.jpg" && b.path == "c/2023-11/a (2).jpg")
        #expect(try f.keep(same, chat: "c", month: "2023-11", name: "a.jpg", date: date).path == a.path)
        #expect(try Data(contentsOf: place.appendingPathComponent(a.path)) == Data(contentsOf: one))
        #expect(files() == ["c/2023-11/a (2).jpg", "c/2023-11/a.jpg"])
        // A link or a directory under the name is neither followed nor replaced.
        try FileManager.default.createSymbolicLink(at: place.appendingPathComponent("c/2023-11/l.jpg"), withDestinationURL: base.appendingPathComponent("target"))
        #expect(try f.keep(one, chat: "c", month: "2023-11", name: "l.jpg", date: date).path == "c/2023-11/l (2).jpg")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("target").path))
    }

    @Test func equalSizeIsNotEqualContent() throws {
        let f = try folder(), one = try source(3000, "one"), two = base.appendingPathComponent("two")
        try Data(repeating: 9, count: 3000).write(to: two)
        _ = try f.keep(one, chat: "c", month: "2023-11", name: "a.jpg", date: date)
        #expect(try f.keep(two, chat: "c", month: "2023-11", name: "a.jpg", date: date).path == "c/2023-11/a (2).jpg")
    }

    @Test(arguments: [false, true])
    func aDamagedCopyIsNotKept(_ noClone: Bool) throws {
        let place = place
        let f = try folder(.init(noClone: noClone, afterStep: { step in
            guard step.hasPrefix("unverified ") else { return }
            let h = try FileHandle(forWritingTo: place.appendingPathComponent("c/2023-11/" + step.dropFirst(11)))
            try h.seek(toOffset: 1500); h.write(Data("!".utf8)); try h.close()
        }))
        #expect(throws: MediaFolder.Failure.sourceChanged) { try f.keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
        #expect(files().isEmpty)
    }

    /// The cloud app has removed the local data: never read (that would download it), and what is there still counts as kept.
    @Test func offloadedFilesAreNotRead() throws {
        _ = try folder().keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date)
        #expect(throws: MediaFolder.Failure.offloaded) { try folder(.init(dataless: true)).keep(source(), chat: "c", month: "2023-11", name: "b.jpg", date: date) }
        #expect(files() == ["c/2023-11/a.jpg"])
    }

    @Test func nothingIsWrittenThroughLinks() throws {
        let f = try folder(), outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("2023-11"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: place.appendingPathComponent("chat"), withDestinationURL: outside)
        try FileManager.default.createDirectory(at: place.appendingPathComponent("ok"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: place.appendingPathComponent("ok/2023-11"), withDestinationURL: outside)
        for chat in ["chat", "ok"] { #expect(throws: MediaFolder.Failure.linked) { try f.keep(source(), chat: chat, month: "2023-11", name: "a.jpg", date: date) } }
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("srclink"), withDestinationURL: source())
        #expect(throws: MediaFolder.Failure.linked) { try f.keep(base.appendingPathComponent("srclink"), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: outside.path) == ["2023-11"])
        // Leftovers are not looked for through a link either.
        let part = outside.appendingPathComponent("2023-11/.\(UUID().uuidString).part")
        try Data("x".utf8).write(to: part)
        f.removeLeftovers()
        #expect(FileManager.default.fileExists(atPath: part.path))
    }

    @Test(arguments: ["..", "a/b", "", ".hidden", "a\nb", "x "])
    func badNamesAreRefused(_ name: String) throws {
        let f = try folder()
        for (c, m, n) in [(name, "m", "n"), ("c", name, "n"), ("c", "m", name)] {
            #expect(throws: MediaFolder.Failure.badName) { try f.keep(source(), chat: c, month: m, name: n, date: date) }
        }
        #expect(files().isEmpty)
    }

    struct Stop: Error {}

    @Test(arguments: ["copied", "finished", "exclusive"], [false, true])
    func anInterruptedCopyHasNoFinalName(_ step: String, _ noRename: Bool) throws {
        let f = try folder(.init(noExclusiveRename: noRename, afterStep: { if $0 == step { throw Stop() } }))
        if step == "exclusive", !noRename { return }
        #expect(throws: Stop.self) { try f.keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
        #expect(files().isEmpty)
        #expect(try folder().keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date).path == "c/2023-11/a.jpg")
    }

    /// A crash can come at any step: whatever has a final name by then is the whole file.
    /// 0: exclusive rename, 1: hard link, 2: neither.
    @Test(arguments: [0, 1, 2], [false, true])
    func aFinalNameOnlyEverHoldsTheWholeFile(_ volume: Int, _ noClone: Bool) throws {
        let src = try source(), whole = try Data(contentsOf: src), dir = place.appendingPathComponent("c/2023-11")
        let seen = Mutex<[String]>([])
        let f = try folder(.init(noClone: noClone, noExclusiveRename: volume > 0, noLink: volume > 1, afterStep: { step in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !MediaFolder.isPart(name) {
                if (try? Data(contentsOf: dir.appendingPathComponent(name))) != whole { seen.withLock { $0.append("\(step): \(name)") } }
            }
        }))
        _ = try f.keep(src, chat: "c", month: "2023-11", name: "a.jpg", date: date)
        #expect(seen.withLock { $0 }.isEmpty, "\(seen.withLock { $0 })")
        #expect(files() == ["c/2023-11/a.jpg"])
    }

    @Test func leftoversOfACrashGoAndNothingElse() throws {
        let f = try folder()
        _ = try f.keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date)
        let dir = place.appendingPathComponent("c/2023-11")
        for name in [".\(UUID().uuidString).part", ".note.part", "\(UUID().uuidString).part", ".\(UUID().uuidString)"] { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        f.removeLeftovers()
        #expect(files().count == 4 && !files().contains { MediaFolder.isPart(($0 as NSString).lastPathComponent) })
    }

    @Test(arguments: [false, true])
    func aSourceThatChangesIsNotKept(_ noLink: Bool) throws {
        let src = try source(), before = try Data(contentsOf: src)
        // Changed after its copy was checked: that copy is what is kept, whole.
        let f = try folder(.init(noExclusiveRename: true, noLink: noLink, afterStep: { if $0 == "exclusive" { try Data("other".utf8).write(to: src) } }))
        let kept = try f.keep(src, chat: "c", month: "2023-11", name: "a.jpg", date: date)
        #expect(try Data(contentsOf: place.appendingPathComponent(kept.path)) == before)
        #expect(throws: (any Error).self) { try folder().keep(source(0, "empty"), chat: "c", month: "2023-11", name: "e", date: date) }
        #expect(throws: (any Error).self) { try folder().keep(base, chat: "c", month: "2023-11", name: "d", date: date) }
    }

    @Test func onlyAnEmptyOrOwnFolderIsTaken() throws {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data().write(to: place.appendingPathComponent(".DS_Store"))
        let first = try MediaFolder.create(at: place, account: "1")
        #expect(try MediaFolder.create(at: place, account: "1").marker == first.marker)
        #expect(throws: MediaFolder.Failure.notOurs) { try MediaFolder.create(at: place, account: "2") }
        #expect(throws: MediaFolder.Failure.notOurs) { try MediaFolder.open(at: place, account: "1", id: "other") }
        #expect(throws: MediaFolder.Failure.notOurs) { try MediaFolder.open(at: base, account: "1") }
        #expect(throws: MediaFolder.Failure.notEmpty) { try MediaFolder.create(at: base, account: "1") }
        #expect(throws: MediaFolder.Failure.missing) { try MediaFolder.create(at: base.appendingPathComponent("no/such"), account: "1") }
        #expect(throws: MediaFolder.Failure.missing) { try MediaFolder.open(at: base.appendingPathComponent("gone"), account: "1") }
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("gone").path))
        let text = try String(contentsOf: place.appendingPathComponent(MediaFolder.markerName), encoding: .utf8)
        #expect(!text.contains("\"1\""))      // the account's id is not in it
    }

    /// Unmounted, renamed or replaced: nothing is written, and nothing is created in its place.
    @Test func aFolderThatWentAwayIsNotReplaced() throws {
        let f = try folder(), moved = base.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: place, to: moved)
        #expect(throws: MediaFolder.Failure.missing) { try f.keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
        #expect(!FileManager.default.fileExists(atPath: place.path))
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        #expect(throws: MediaFolder.Failure.missing) { try f.keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
        #expect(files().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path) == [MediaFolder.markerName])
        #expect(try MediaFolder.open(at: moved, account: "1", id: f.marker.id).marker == f.marker)
    }

    @Test func lowSpaceAndNoPermissionAreReported() throws {
        _ = try folder()
        let full = try MediaFolder.open(at: place, account: "1", freeSpace: { _ in MediaFolder.reserve + 2999 })
        #expect(throws: MediaFolder.Failure.noSpace) { try full.keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
        chmod(place.path, 0o555)
        defer { chmod(place.path, 0o755) }
        #expect(throws: MediaFolder.Failure.refused) { try folder().keep(source(), chat: "c", month: "2023-11", name: "a.jpg", date: date) }
    }

    @Test func hashesAreKeyedPerFolder() throws {
        let a = try folder()
        let b = try MediaFolder.create(at: base.appendingPathComponent("Other"), account: "1")
        #expect(a.hash("7|1") == a.hash("7|1") && a.hash("7|1") != a.hash("7|2") && a.hash("7|1") != b.hash("7|1") && a.hash("7|1").count == 10)
    }
}
