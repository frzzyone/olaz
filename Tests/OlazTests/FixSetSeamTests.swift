import AppKit
import Foundation
import Testing
@testable import Olaz

/// What falls between two parts of the app: banners and drafts, crashes and migrations, sockets and the log.
@MainActor
@Suite(.serialized)
struct FixSetSeamTests {
    private static let page = ["index.html": "<html><body><script>window.seen={main:{}}</script></body></html>"]

    /// A banner reply that fails after the account signed out must not reach the next account's composer.
    @Test(arguments: [false, true])
    func lateBannerReplyStaysWithItsAccount(_ signsOut: Bool) async throws {
        _ = NSApplication.shared
        let harness = try HostHarness(files: Self.page)
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["main"])
        _ = await harness.host.evaluate("window.__zaloChat = Object.assign({}, window.__zaloChat, {sendText: () => new Promise(r => setTimeout(() => r('failed'), 400))})")
        let engine = ZaloEngine()
        engine.host = harness.host
        engine.conversationActions.hiddenKnown = true
        let notifier = NativeNotifier.shared, before = notifier.engine
        notifier.engine = engine
        defer { notifier.engine = before }
        let reply = Task { await notifier.reply("secret", to: "c1") }
        try await Task.sleep(for: .milliseconds(150))
        if signsOut { engine.resetDrafts() }
        await reply.value
        #expect(engine.failedDrafts.has("c1") == !signsOut)
    }

    /// The dead page's migration ends at once, whether or not the reload gets as far as navigating.
    @Test func crashEndsThePageBeforeTheReload() async throws {
        let userData = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-seam-\(UUID())", isDirectory: true)
        let mainProcess = ZaloMainProcess(platform: ZaloPlatform(appVersion: "0", userData: userData))
        let sqlite = try #require(mainProcess.sqlite)
        let harness = try HostHarness(files: Self.page) { sqlite.install(on: $0) }
        defer { harness.host.shutdown() }
        mainProcess.host = harness.host
        harness.host.onPageEvent = { if case .startedLoading = $0 { mainProcess.pageDidStartLoading() } }
        _ = try await harness.load(expecting: ["main"])
        let opened = await harness.host.evaluate("return await window.__zaloBridge.callAsync('$znode.sqliteHost.open', ['m', 5, false])") as? [String: Any]
        #expect(opened?["migrate"] as? Bool == true)
        let waiting = Task { try await sqlite.open("m", requestedVersion: 5, sessional: false).migrate }
        try await Task.sleep(for: .milliseconds(200))
        // No suspension from here on: a navigation could not have started yet.
        var ended = false
        harness.host.onPageEvent = { if case .startedLoading = $0 { ended = true; mainProcess.pageDidStartLoading() } }
        harness.host.webViewWebContentProcessDidTerminate(harness.host.webView)
        harness.host.webView.stopLoading()
        #expect(ended)
        #expect(try await waiting.value)
    }

    /// Socket diagnostics name the host and the numbers, never a path, a parameter or text from the other side.
    @Test func socketDiagnosticsHoldNoPrivateText() async throws {
        let harness = try HostHarness(files: Self.page)
        defer { harness.host.shutdown() }
        var lines: [String] = []
        harness.host.network.socketTrace = { lines.append($0) }
        _ = try await harness.load(expecting: ["main"])
        _ = await harness.host.evaluate("new WebSocket('ws://127.0.0.1:9/private-path/x?private_param=private-value')")
        for _ in 0..<160 where !lines.contains(where: { $0.contains("closed") || $0.contains("failed") }) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(lines.contains { $0.contains("open 127.0.0.1") })
        #expect(lines.contains { $0.contains("closed") || $0.contains("failed") })
        for line in lines { #expect(!line.contains("private"), "\(line)") }
    }

    @Test func socketCloseReasonsAndHelperErrorsAreNotLogged() {
        let network = NetworkProxy(userAgent: "t")
        var lines: [String] = []
        network.socketTrace = { lines.append($0) }
        network.handleHelperSocketEvent(7, .closed(code: 4001, reason: "private reason"))
        network.handleHelperSocketEvent(7, .error("Get \"https://host/private-path?token=private\": EOF"))
        #expect(lines.count == 2 && lines[0].contains("4001"))
        for line in lines { #expect(!line.contains("private"), "\(line)") }
    }
}
