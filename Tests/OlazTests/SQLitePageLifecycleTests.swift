import Foundation
import Testing
import WebKit
@testable import Olaz

/// The schema migration of a database belongs to the page that was told to run it, on a real host and bridge.
@MainActor
@Suite(.serialized)
struct SQLitePageLifecycleTests {
    private static let open = "return await window.__zaloBridge.callAsync('$znode.sqliteHost.open', ['user/messages', 5, false])"

    /// The script's result, or nil when the page has not answered within `seconds`.
    private func evaluate(_ script: String, on host: OfficialClientHost, within seconds: Double) async -> [String: Any]? {
        var result: [String: Any]?
        var done = false
        Task { result = await host.evaluate(script) as? [String: Any]; done = true }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !done { try? await Task.sleep(for: .milliseconds(20)) }
        return result
    }

    @Test func aPageThatNavigatesAwayGivesUpItsMigration() async throws {
        let userData = FileManager.default.temporaryDirectory.appendingPathComponent("OlazSQLitePage-\(UUID().uuidString)", isDirectory: true)
        let mainProcess = ZaloMainProcess(platform: ZaloPlatform(appVersion: "0", userData: userData))
        let sqlite = try #require(mainProcess.sqlite)
        let harness = try HostHarness(files: ["index.html": "<html><body><script>window.seen={main:{}}</script></body></html>"]) { sqlite.install(on: $0) }
        mainProcess.host = harness.host
        harness.host.onPageEvent = { if case .startedLoading = $0 { mainProcess.pageDidStartLoading() } } // as ZaloEngine does

        _ = try await harness.load(expecting: ["main"])
        #expect(await evaluate(Self.open, on: harness.host, within: 5)?["migrate"] as? Bool == true)
        // The page reloads (logout, a WebContent crash, the official "restart") before it reports `migrated`.
        _ = await harness.host.evaluate("window.previousPage = true")
        harness.host.load(.main, query: [:])
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, await harness.host.evaluate("return window.previousPage !== true && !!window.seen") as? Bool != true {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await evaluate(Self.open, on: harness.host, within: 5)?["migrate"] as? Bool == true)
        harness.host.shutdown()
    }
}
