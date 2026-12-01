import Foundation
import Testing
import WebKit
@testable import Olaz

/// The renderer's page is never on screen. Left to itself macOS gives it background priority and slows its timers: on a busy Mac
/// messages that are in the database here took minutes (seen live).
@Suite(.serialized) @MainActor struct AwakeTests {
    private func pri(_ pid: Int) -> Int {
        let ps = Process(), out = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "pri=", "-p", "\(pid)"]
        ps.standardOutput = out
        try? ps.run()
        ps.waitUntilExit()
        return Int(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    /// WebKit still has the switches. They are not public: without them the page works, only slower.
    @Test func webKitHasTheSwitches() {
        let preferences = WKPreferences()
        #expect(OfficialClientHost.keepAwake(preferences) == OfficialClientHost.throttles.count)
        for name in OfficialClientHost.throttles {
            let getter = NSSelectorFromString("_" + name.prefix(1).lowercased() + name.dropFirst())
            #expect(preferences.responds(to: getter) && preferences.value(forKey: "_" + name.prefix(1).lowercased() + name.dropFirst()) as? Bool == false, "\(name)")
        }
    }

    @Test func theTimersOfAHiddenPageRunAtFullSpeed() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        OfficialClientHost.keepAwake(config.preferences)
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 200), configuration: config)
        view.loadHTMLString("<script>var n = 0; setInterval(function () { n++; }, 50);</script>", baseURL: nil)
        try await Task.sleep(for: .seconds(6))
        let state = try await view.evaluateJavaScript("document.visibilityState") as? String
        let ticks = try await view.evaluateJavaScript("n") as? Int ?? 0
        #expect(state == "hidden", "it is not shown to anyone")
        // Throttled, it is one a second.
        #expect(ticks > 15, "\(ticks)")
        #expect(pri(view.value(forKey: "_webProcessIdentifier") as? Int ?? 0) > 4)
    }
}
