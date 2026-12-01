import AppKit

/// Protects a running phone sync: the Mac does not go to idle sleep, and quitting asks first.
@MainActor
enum TransferGuard {
    private static var activity: NSObjectProtocol?
    static var isHoldingAwake: Bool { activity != nil }

    static func update(_ state: MessageTransferState?) {
        if state?.isRunning == true {
            activity = activity ?? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Zalo message sync")
        } else if let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    static func terminateReply(confirm: () -> Bool) -> NSApplication.TerminateReply {
        !isHoldingAwake || confirm() ? .terminateNow : .terminateCancel
    }

    static func confirmQuit() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Đang đồng bộ tin nhắn từ điện thoại"
        alert.informativeText = "Nếu thoát bây giờ, quá trình đồng bộ sẽ bị gián đoạn."
        alert.addButton(withTitle: "Tiếp tục đồng bộ")
        alert.addButton(withTitle: "Thoát").hasDestructiveAction = true
        NSApp.activate()                // quitting from the Dock does not bring the window forward
        return alert.runModal() == .alertSecondButtonReturn
    }
}

final class OlazAppDelegate: NSObject, NSApplicationDelegate {
    /// Messages arrive, and are announced, while other apps are in front: no App Nap. The Mac may go to sleep all the same.
    private let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Zalo messages")

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        TransferGuard.terminateReply(confirm: TransferGuard.confirmQuit)
    }
}
