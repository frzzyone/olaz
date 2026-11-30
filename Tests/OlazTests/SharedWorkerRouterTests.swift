import Foundation
import Testing
@testable import Olaz

/// Tasks between the main page and the hidden worker page (cloud scan, phone sync…) when one of them goes away.
@MainActor
@Suite struct SharedWorkerRouterTests {
    private let main = ZaloBridge(), worker = ZaloBridge(), router = SharedWorkerRouter()

    init() {
        router.install(on: main); router.install(on: worker)
        router.registerWorker(worker)
    }

    @discardableResult
    private func call(_ bridge: ZaloBridge, _ channel: String, _ args: [Any]) async throws -> Any? { try await bridge.handler(channel)?(args) }

    private func run(_ type: String, handledBy handler: ZaloBridge, from requester: ZaloBridge, id: String = "1") async throws {
        try await call(handler, "shared-worker-handle", [type])
        try await call(requester, "shared-worker-run", [["id": id, "type": type]])
    }

    /// The worker page crashed and reloads: nobody will ever answer what it was doing.
    @Test func tasksOfAnEndedPageAreInterrupted() async throws {
        var answers: [[String: Any]] = []
        router.onRespond = { answers.append($0) }
        try await run("SYNC", handledBy: worker, from: main)
        try await run("UI", handledBy: main, from: worker, id: "2")
        #expect(router.pendingCount == 2)
        router.pageEnded(worker)
        #expect(router.pendingCount == 0)
        // The main page is told about its task. The worker's own request died with the page that asked.
        #expect(answers.count == 1)
        #expect(answers.first?["id"] as? String == "1")
        #expect((answers.first?["error"] as? [String: Any])?["name"] as? String == "WorkerInterrupted")
    }

    /// Until the reloaded page registers again, its old handlers must not swallow new tasks.
    @Test func handlersOfAnEndedPageAreForgotten() async throws {
        var answers: [[String: Any]] = []
        router.onRespond = { answers.append($0) }
        try await run("SYNC", handledBy: worker, from: main)
        router.pageEnded(worker)
        answers = []
        try await call(main, "shared-worker-run", [["id": "3", "type": "SYNC"]])
        #expect(router.pendingCount == 0)
        #expect(answers.count == 1)
        try await call(worker, "shared-worker-handle", ["SYNC"])
        try await call(main, "shared-worker-run", [["id": "4", "type": "SYNC"]])
        #expect(router.pendingCount == 1)
    }

    @Test func theOtherPagesTasksContinue() async throws {
        try await run("UI", handledBy: main, from: main)
        router.pageEnded(worker)
        #expect(router.pendingCount == 1)
    }

    /// The app reports both pages' ends.
    @Test func mainProcessReportsPageEnds() async throws {
        let process = ZaloMainProcess(platform: ZaloPlatform(appVersion: "0", userData: FileManager.default.temporaryDirectory.appendingPathComponent("olaz-router-\(UUID())")))
        let harness = try HostHarness(files: ["index.html": "<script>window.seen={main:{}}</script>"])
        defer { harness.host.shutdown() }
        process.host = harness.host
        process.sharedWorker.install(on: harness.host.bridge)
        process.sharedWorker.install(on: worker)
        process.sharedWorker.registerWorker(worker)
        try await run("UI", handledBy: harness.host.bridge, from: worker)
        #expect(process.sharedWorker.pendingCount == 1)
        process.pageDidStartLoading()
        #expect(process.sharedWorker.pendingCount == 0)
    }
}
