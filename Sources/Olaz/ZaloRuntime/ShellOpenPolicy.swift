import AppKit
import UniformTypeIdentifiers

/// Decides what may be handed to `NSWorkspace.open`: documents and folders, never something that runs code.
/// File names come from senders and paths from the renderer, so neither is trusted.
enum ShellOpenPolicy {
    private static let blockedExtensions: Set<String> = [
        "command", "tool", "terminal", "fileloc", "webloc", "inetloc", "pkg", "mpkg", "app",
        "scpt", "scptd", "workflow", "action", "sh", "bash", "zsh", "csh", "ksh", "jar", "dylib", "bundle",
        "url", "jnlp", "mobileconfig", "configprofile", "prefpane", "saver", "shortcut", "webarchive",
    ]
    private static let blockedTypes = ["com.apple.installer-package-archive", "com.apple.finder.fileloc", "com.apple.terminal.shell-script",
                                       "com.apple.web-internet-location", "com.apple.application-script-binary"].compactMap { UTType($0) }
        + [.executable, .applicationBundle, .package, .shellScript, .script, .internetLocation]

    private static func mayExecute(_ type: UTType) -> Bool { blockedTypes.contains { type.conforms(to: $0) } }

    private static func mayExecute(extension ext: String) -> Bool {
        guard !ext.isEmpty else { return false }
        return blockedExtensions.contains(ext.lowercased()) || (UTType(filenameExtension: ext).map(mayExecute) ?? false)
    }

    /// Whether the type of a file, by its own name or the name it is shown under, could run code when opened.
    static func mayExecute(_ file: URL, displayName: String) -> Bool {
        mayExecute(extension: file.pathExtension) || mayExecute(extension: (displayName as NSString).pathExtension)
    }

    /// Looks at the item itself too: what a link leads to, the real content type, bundles and the execute bit.
    static func mayOpen(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        if mayExecute(resolved, displayName: url.lastPathComponent) { return false }
        guard let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isApplicationKey, .isPackageKey, .isAliasFileKey, .contentTypeKey])
        else { return false }
        // A Finder alias opens its target, which the folder check never saw.
        if values.isApplication == true || values.isPackage == true || values.isAliasFile == true { return false }
        // A plain folder opens in Finder; its own type and its search (x) permission do not matter.
        if values.isDirectory == true { return true }
        if let type = values.contentType, mayExecute(type) { return false }
        return !FileManager.default.isExecutableFile(atPath: resolved.path)
    }

    struct Workspace {
        var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
        var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    /// Electron `shell.openPath` / `shell.showItemInFolder`, confined to the folders the renderer may read.
    @MainActor
    static func perform(_ operation: String, path: String, platform: ZaloPlatform, workspace: Workspace = Workspace()) -> Bool {
        guard platform.isReadable(path), FileManager.default.fileExists(atPath: path) else {
            EngineLog.shared.refused("open", "outside the readable folders")
            return false
        }
        let url = URL(fileURLWithPath: path)
        if operation == "showItemInFolder" {
            workspace.reveal(url)
            return true
        }
        guard mayOpen(url) else {
            EngineLog.shared.refused("open", "may run code")
            workspace.reveal(url)
            return false
        }
        return workspace.open(url)
    }
}
