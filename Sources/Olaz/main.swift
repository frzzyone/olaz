import AppKit

// `Olaz --engine-probe [login|main] [seconds]` runs the runtime harness;
// otherwise the SwiftUI app starts.
if CommandLine.arguments.contains("--engine-probe") {
    MainActor.assumeIsolated {
        EngineProbe.run(arguments: Array(CommandLine.arguments.dropFirst()))
    }
} else {
    // Two copies would share one database, cookie jar and runtime folder.
    if !InstanceLock.acquire() {
        MainActor.assumeIsolated { InstanceLock.activateOther() }
        exit(0)
    }
    // Before anything opens cookies, WebKit storage or preferences: they are keyed by bundle id.
    MainActor.assumeIsolated { LegacyMigration.runIfNeeded() }
    OlazApp.main()
}
