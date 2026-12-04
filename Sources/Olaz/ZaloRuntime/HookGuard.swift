import Foundation

/// The official methods the adapters look up by name (`typeof x.name === 'function'`), checked once per Zalo version against
/// that version's code: a Zalo that renamed one says so in the log, instead of a feature that quietly stops working.
enum HookGuard {
    static func names(in scripts: [String]) -> Set<String> {
        let re = try! NSRegularExpression(pattern: #"typeof [A-Za-z_$][\w$.?]*\.([A-Za-z_$][\w$]*) === 'function'"#)
        var out = Set<String>()
        for s in scripts {
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                guard let r = Range(m.range(at: 1), in: s) else { continue }
                let name = String(s[r])
                if name.count >= 3, !name.hasPrefix("__") { out.insert(name) }   // `__…`: Olaz's own
            }
        }
        return out
    }

    /// The names that are in none of the files.
    static func missing(_ names: Set<String>, in files: [Data]) -> [String] {
        names.filter { name in
            let needle = Array(name.utf8)
            return !files.contains { file in
                file.withUnsafeBytes { raw in
                    needle.withUnsafeBytes { memmem(raw.baseAddress, raw.count, $0.baseAddress, $0.count) != nil }
                }
            }
        }.sorted()
    }

    static func line(missing: [String], of count: Int, version: String) -> String {
        missing.isEmpty ? "hooks: all \(count) names the adapters use are in Zalo \(version)"
            : "hooks: \(missing.count) of \(count) names the adapters use are not in Zalo \(version): \(missing.joined(separator: ", "))"
    }

    /// In the background, once per Zalo version; what is missing is said again at every start.
    static func check(_ asar: AsarArchive, version: String, defaults: UserDefaults = .standard,
                      log: @escaping @Sendable (String) -> Void) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }   // not for tests booting an engine on a fake install
        let key = "hookGuard"
        if let seen = defaults.stringArray(forKey: key), seen.first == version {
            if seen.count > 1 { log(line(missing: Array(seen.dropFirst()), of: defaults.integer(forKey: key + ".count"), version: version)) }
            return
        }
        guard let dir = ResourceLocator.url(forSubdirectory: "HostScripts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let names = Self.names(in: files.filter { $0.pathExtension == "js" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) })
        nonisolated(unsafe) let store = defaults   // thread-safe
        Task.detached(priority: .utility) {
            let code = asar.paths(withPrefix: "pc-dist/").filter { $0.hasSuffix(".js") }.compactMap(asar.read)
            guard !code.isEmpty else { return }
            let missing = Self.missing(names, in: code)
            log(line(missing: missing, of: names.count, version: version))
            store.set([version] + missing, forKey: key)
            store.set(names.count, forKey: key + ".count")
        }
    }
}
