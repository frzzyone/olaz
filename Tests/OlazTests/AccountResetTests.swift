import Foundation
import Testing
@testable import Olaz

/// Signing out (here, or by the server) leaves nothing of the account in the engine for the next one.
@MainActor
struct AccountResetTests {
    /// What describes the device or the app run, not the account: it survives a sign-out.
    static let deviceLevel: Set<String> = [
        "phase", "clientVersion", "recentLog", "signOutNotice", "isDebugRendererVisible",
        "host", "mainProcess", "localMedia", "mediaKeeper", "platform", "loginTimeout", "runtimeInstall", "screenCaptureTool",
    ]
    /// Reference types whose own account state is reset elsewhere (asserted below where it can be read).
    static let references: Set<String> = ["conversationUI", "mediaResolver"]

    /// The engine's stored properties by name (`@Observable` stores `x` as `_x`).
    private func state(of engine: ZaloEngine) -> [String: String] {
        var out: [String: String] = [:]
        for child in Mirror(reflecting: engine).children {
            guard let label = child.label, !label.hasPrefix("_$") else { continue }
            out[label.hasPrefix("_") ? String(label.dropFirst()) : label] = String(reflecting: child.value)
        }
        return out
    }

    @Test func everyAccountValueIsGoneAfterASignOut() throws {
        let fresh = state(of: ZaloEngine())
        let engine = ZaloEngine()
        let message = try #require(ChatMessage(json: ["id": "1", "kind": ["type": "text"]], fallbackConversation: "c1"))

        // An account in use: every per-account value holds something.
        engine.handle(state: ["page": "main", "user": ["userId": "u1", "displayName": "First Account", "phoneNumber": "0900000000"]])
        engine.handle(state: ["page": "main", "conversations": [["id": "c1", "name": "A friend of the first account"]], "reset": true])
        engine.openConversationId = "c1"
        engine.failedDrafts.stash(ComposerDraft(text: "unsent"), for: "c1")
        engine.messages = ["c1": [message]]
        engine.hasMoreHistory = ["c1": true]
        engine.historyTicks = ["c1": 1]
        engine.awayFromNewest = ["c1"]
        engine.typing = ["c1": "A friend"]
        engine.transfer = MessageTransferState(phase: .transferring, syncedConversations: 1)
        engine.canStartTransfer = true
        engine.transferStartBlockedReason = "WORKER_NOT_READY"
        engine.selfConversationId = "u1"
        engine.navigationRequest = "c1"
        engine.conversationExtras.listIds = ["c1"]
        engine.conversationActions.hiddenKnown = true
        engine.conversationPrompt = .delete(id: "c1")
        engine.contacts.pendingRequestCount = 3
        engine.notificationSettings.enabled = false
        engine.notificationSettings.mutes = ["c1": MuteInfo(startTime: 0, duration: -1)]
        engine.cloud.changed = 1
        engine.call.busy = true
        engine.call.incoming = CallState.Incoming(name: "A friend", group: false)
        engine.polls.failed = ["p1"]
        engine.composerConfirm = ComposerConfirm(id: "1", conversationId: "c1", title: "", message: "", ok: "", cancel: "")
        engine.queuedComposerConfirms = [ComposerConfirm(id: "2", conversationId: "c1", title: "", message: "", ok: "", cancel: "")]
        engine.screenshotShare = ScreenshotShare(conversationId: "c1")
        engine.screenCaptureNeedsPermission = true
        engine.forwardRequest = ForwardRequest(conversationId: "c1", message: message)
        engine.messageConfirm = MessageActionConfirm(conversationId: "c1", action: .unpin(ref: "r"), title: "", message: "", ok: "")
        engine.deleteUndo = DeleteUndo(id: "1", conversationId: "c1", count: 1, deadline: .now)
        engine.pins = ["c1": PinnedList(json: [:])]
        engine.messageActionsBusy = ["c1|1|pin"]
        engine.conversationUI.unlock("c1")
        engine.conversationUI.setPinSearch(["c1"])
        engine.conversationUI.show(.success, "done")

        // Every stored property is either device-level or an account value this test filled in: a property added
        // later must be put on one side.
        let used = state(of: engine)
        #expect(Set(used.keys) == Set(fresh.keys))
        let account = Set(fresh.keys).subtracting(Self.deviceLevel).subtracting(Self.references)
        for name in account.sorted() where used[name] == fresh[name] { Issue.record("\(name) is not classified: device-level, or filled in above?") }

        engine.forgetAccount()

        let after = state(of: engine)
        for name in account.sorted() where after[name] != fresh[name] { Issue.record("\(name) survives a sign-out: \(after[name] ?? "")") }
        #expect(engine.conversationUI.unlockedId == nil && engine.conversationUI.pinSearchIds.isEmpty && engine.conversationUI.toast == nil)
    }

    @Test func whatDescribesTheDeviceStays() {
        let engine = ZaloEngine()
        engine.notificationSettings.authorization = .denied
        engine.call.helperProblem = "missing"
        engine.call.nativeRunning = true
        engine.call.nativePID = 42
        engine.call.nativeState = "running"
        engine.forgetAccount()
        #expect(engine.notificationSettings.authorization == .denied)
        #expect(engine.call.helperProblem == "missing" && engine.call.nativeRunning && engine.call.nativePID == 42 && engine.call.nativeState == "running")
    }

    /// Both ways out go through the same reset.
    @Test func bothSignOutPathsUseTheReset() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Olaz/ZaloRuntime/ZaloEngine.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        // `logOut()` clears the real app's cookies and `.loggedOut` is private, so neither is run here.
        #expect(source.components(separatedBy: "\n            resetAccountState()\n").count - 1 == 1, "the .loggedOut handler")
        #expect(source.components(separatedBy: "\n        resetAccountState()\n        refreshQR()").count - 1 == 1, "logOut()")
        NativeNotifier.shared.resetForLogout()   // outside an app bundle there is no notification centre: must not trap
    }
}
