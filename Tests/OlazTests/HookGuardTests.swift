import Testing
import Foundation
@testable import Olaz

@Suite struct HookGuardTests {
    private static let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/Olaz/HostScripts")

    @Test func namesComeFromTheAdaptersLookups() throws {
        let names = HookGuard.names(in: ["if (typeof ex.createNotifyForMessages === 'function' && typeof o?.isMuted === 'function') {}",
                                         "typeof window.__zaloDI === 'function'; typeof x.a === 'function'"])
        #expect(names == ["createNotifyForMessages", "isMuted"], "Olaz's own and one-letter names are left out")
        let real = try FileManager.default.contentsOfDirectory(at: Self.scripts, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "js" }.map { try String(contentsOf: $0, encoding: .utf8) }
        let all = HookGuard.names(in: real)
        #expect(all.count > 100 && all.contains("createNotifyForMessages") && all.contains("getConvByIdSync"), "\(all.count)")
    }

    @Test func whatTheCodeLacksIsSaid() {
        let code = [Data("class A{isMuted(e){}onMute(){}}".utf8), Data("x.createNotifyForMessages(a)".utf8)]
        #expect(HookGuard.missing(["isMuted", "createNotifyForMessages", "onUnMute"], in: code) == ["onUnMute"])
        #expect(HookGuard.line(missing: ["onUnMute"], of: 3, version: "26.11").hasSuffix("are not in Zalo 26.11: onUnMute"))
        #expect(HookGuard.line(missing: [], of: 3, version: "26.11").contains("all 3"))
    }
}
