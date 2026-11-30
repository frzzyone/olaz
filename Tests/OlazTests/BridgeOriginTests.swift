import Foundation
import Testing
import WebKit
@testable import Olaz

/// A real `OfficialClientHost` on a generated archive, so WebKit itself decides every frame's origin.
@MainActor
struct HostHarness {
    final class Log {
        var sync: [String] = []
        var messages: [String] = []
        var states: [String] = []
        var consoleLines: [String] = []
    }

    let host: OfficialClientHost
    let log = Log()

    init(files: [String: String], configure: (ZaloBridge) -> Void = { _ in }) throws {
        let log = self.log
        let info = OfficialZaloInstall.Info(appURL: URL(fileURLWithPath: "/"), version: "0",
                                            clientVersion: ClientFingerprint.defaultClientVersion,
                                            asar: try AsarArchive(url: try Self.archive(files)))
        host = OfficialClientHost(install: info, userAgent: "olaz-test") { bridge in
            bridge.declareGlobal("$zelectron")
            bridge.sync("probe.sync") { log.sync.append($0.string(0) ?? "?"); return "pong" }
            bridge.async("probe.message") { log.messages.append($0.string(0) ?? "?"); return "pong" }
            configure(bridge)
        }
        host.onState = { if let from = $0["from"] as? String { log.states.append(from) } }  // adapters post their own
        host.onConsole = { log.consoleLines.append($0) }
    }

    /// `app.asar` holding `pc-dist/<name>` files.
    static func archive(_ files: [String: String]) throws -> URL {
        var tree: [String: Any] = [:]
        var payload = Data()
        for (name, text) in files {
            tree[name] = ["size": text.utf8.count, "offset": String(payload.count)]
            payload += Data(text.utf8)
        }
        let json = try JSONSerialization.data(withJSONObject: ["files": ["pc-dist": ["files": tree]]])
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        let padded = (json.count + 3) & ~3
        let header = u32(padded + 4) + u32(json.count) + json + Data(count: padded - json.count)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-test-\(UUID()).asar")
        try (u32(4) + u32(header.count) + header + payload).write(to: url)
        return url
    }

    /// Polls the page's `window.seen` until every expected frame reported (or 15 s passed).
    func load(expecting names: Set<String>) async throws -> [String: [String: Any]] {
        host.load(.main, query: [:])
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            let seen = await host.evaluate("return window.seen || {}") as? [String: [String: Any]] ?? [:]
            if names.isSubset(of: Set(seen.keys)) { return seen }
        }
        Issue.record("frames never reported")
        return [:]
    }
}

@MainActor
@Suite(.serialized)
struct BridgeOriginTests {
    static let app: Set<String> = ["main", "srcdoc", "blob"]
    static let foreign: Set<String> = ["sandbox", "data"]

    /// Attempts everything a frame could try, then reports to the top page (postMessage works across origins).
    static func attack(_ who: String) -> String {
        """
        <script>(async()=>{
        const r={spec:typeof __zaloBridgeSpec,net:typeof __zaloNet,z:typeof $zelectron==='undefined'?'undefined':'object'};
        const send=async(h,m)=>{try{await webkit.messageHandlers[h].postMessage(m);return 'ok'}catch(e){return String(e&&e.message||e)}};
        r.bridge=await send('zbridge',{kind:'call',path:'probe.message',args:['\(who)']});
        r.znet=await send('znet',{op:'ws.close',id:999});
        try{webkit.messageHandlers.zstate.postMessage({from:'\(who)'})}catch(e){}
        try{webkit.messageHandlers.zlog.postMessage('line-\(who)')}catch(e){}
        const u='zalo-app://local/__olaz/bridge-sync',b=JSON.stringify({path:'probe.sync',args:['\(who)-nocors']});
        try{await fetch(u,{method:'POST',mode:'no-cors',body:b})}catch(e){}
        try{const x=new(window.__zaloNativeXHR||XMLHttpRequest)();x.open('POST',u,false);x.send(JSON.stringify({path:'probe.sync',args:['\(who)-xhr']}));r.xhr=x.responseText}catch(e){r.xhr='threw'}
        top.postMessage({who:'\(who)',r},'*');
        })()</script>
        """
    }

    static func page() -> String {
        func attribute(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;") }
        let data = attack("data").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let blob = Data(attack("blob").utf8).base64EncodedString()
        return """
        <html><body><script>window.seen={};addEventListener('message',e=>{window.seen[e.data.who]=e.data.r})</script>
        \(attack("main"))
        <iframe srcdoc="\(attribute(attack("srcdoc")))"></iframe>
        <iframe sandbox="allow-scripts" srcdoc="\(attribute(attack("sandbox")))"></iframe>
        <iframe src="data:text/html,\(data)"></iframe>
        <script>const f=document.createElement('iframe');f.src=URL.createObjectURL(new Blob([atob('\(blob)')],{type:'text/html'}));document.body.append(f)</script>
        </body></html>
        """
    }

    func run() async throws -> (HostHarness, [String: [String: Any]]) {
        let harness = try HostHarness(files: ["index.html": Self.page()])
        let seen = try await harness.load(expecting: Self.app.union(Self.foreign))
        return (harness, seen)
    }

    @Test func onlyAppFramesReachTheNativeHandlers() async throws {
        let (harness, seen) = try await run()
        defer { harness.host.shutdown() }
        for who in Self.app { #expect(seen[who]?["bridge"] as? String == "ok", "\(who)"); #expect(seen[who]?["znet"] as? String == "ok", "\(who)") }
        for who in Self.foreign {
            #expect((seen[who]?["bridge"] as? String)?.contains("EACCES") == true, "\(who)")
            #expect((seen[who]?["znet"] as? String)?.contains("EACCES") == true, "\(who)")
        }
        #expect(Set(harness.log.messages) == Self.app)
        #expect(Set(harness.log.states) == Self.app)
        #expect(harness.log.consoleLines.contains("line-main"))
        for who in Self.foreign { #expect(!harness.log.consoleLines.contains("line-\(who)"), "\(who)") }
    }

    /// WebKit omits `Origin` on a foreign frame's `no-cors` POST and lets it through to the scheme handler, so a
    /// missing header must count as foreign.
    @Test func bridgeSyncRunsOnlyWithTheAppOrigin() async throws {
        let (harness, seen) = try await run()
        defer { harness.host.shutdown() }
        for who in Self.foreign {
            #expect(!harness.log.sync.contains("\(who)-nocors"), "\(who) without Origin")
            #expect(!harness.log.sync.contains("\(who)-xhr"), "\(who) with Origin: null")
        }
        for who in Self.app { #expect(harness.log.sync.contains("\(who)-xhr"), "\(who)") }
        #expect((seen["main"]?["xhr"] as? String)?.contains("pong") == true)
    }

    /// A foreign frame must not be able to choose an app page, its query and its window.name.
    @Test func foreignFramesCannotHostAppPages() async throws {
        let inner = "<script>webkit.messageHandlers.zbridge.postMessage({kind:'call',path:'probe.message',args:['inner-'+location.search]})</script>"
        func frame(_ who: String) -> String { "<iframe src='zalo-app://local/inner.html?\(who)'></iframe>" }
        let data = frame("data").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let harness = try HostHarness(files: ["inner.html": inner, "index.html": """
            <script>window.seen={main:{}}</script>\(frame("own"))<iframe srcdoc="\(frame("srcdoc"))"></iframe>
            <iframe src="data:text/html,\(data)"></iframe><iframe sandbox="allow-scripts allow-same-origin allow-top-navigation" src="data:text/html,\(data)"></iframe>
            """])
        defer { harness.host.shutdown() }
        _ = try await harness.load(expecting: ["main"])
        for _ in 0..<60 where Set(harness.log.messages).count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(Set(harness.log.messages) == ["inner-?own", "inner-?srcdoc"])
    }

    @Test func hostScriptsRunOnlyInAppDocuments() async throws {
        let (harness, seen) = try await run()
        defer { harness.host.shutdown() }
        for who in Self.app { for key in ["spec", "net", "z"] { #expect(seen[who]?[key] as? String == "object", "\(who).\(key)") } }
        for who in Self.foreign { for key in ["spec", "net", "z"] { #expect(seen[who]?[key] as? String == "undefined", "\(who).\(key)") } }
    }
}

@MainActor
@Suite(.serialized)
struct BridgeBoundaryRules {
    @Test(arguments: [("zalo-app", "local", 0, true), ("zalo-app", "other", 0, false), ("zalo-app", "local", 8080, false),
                      ("", "", 0, false), ("https", "local", 0, false), ("zalo-app", "", 0, false)])
    func appOrigin(_ proto: String, _ host: String, _ port: Int, _ expected: Bool) {
        #expect(OfficialClientHost.isAppOrigin(protocol: proto, host: host, port: port) == expected)
    }

    @Test(arguments: [
        // url, main, subframe, new window
        ("zalo-app://local/index.html", "allow", "allow", "cancel"),
        ("ZALO-APP://local/index.html", "allow", "allow", "cancel"),
        ("zalo-app://other/index.html", "cancel", "cancel", "cancel"),
        ("zalo-app://local:8080/index.html", "cancel", "cancel", "cancel"),
        ("about:blank", "allow", "allow", "cancel"),
        ("about:srcdoc", "cancel", "allow", "cancel"),
        ("data:text/html,x", "cancel", "allow", "cancel"),
        ("blob:zalo-app://local/1", "cancel", "allow", "cancel"),
        ("https://zalo.me/", "openExternally", "allow", "openExternally"),
        ("HTTPS://zalo.me/", "openExternally", "allow", "openExternally"),
        ("http://zalo.me/", "openExternally", "cancel", "openExternally"),
        ("file:///etc/passwd", "cancel", "cancel", "cancel"),
        ("zalo://open", "cancel", "cancel", "cancel"),
        ("javascript:1", "cancel", "cancel", "cancel"),
    ])
    func navigation(_ text: String, _ main: String, _ sub: String, _ newWindow: String) throws {
        let url = try #require(URL(string: text))
        #expect("\(OfficialClientHost.navigation(to: url, in: .main, trusted: true))" == main)
        #expect("\(OfficialClientHost.navigation(to: url, in: .sub, trusted: true))" == sub)
        #expect("\(OfficialClientHost.navigation(to: url, in: .newWindow, trusted: true))" == newWindow)
        // The same from a foreign frame: app pages are refused, the rest is unchanged.
        let isAppPage = url.scheme?.lowercased() == "zalo-app"
        #expect("\(OfficialClientHost.navigation(to: url, in: .main, trusted: false))" == (isAppPage ? "cancel" : main))
        #expect("\(OfficialClientHost.navigation(to: url, in: .sub, trusted: false))" == (isAppPage ? "cancel" : sub))
    }

    @Test func refusedNavigationsAreLoggedAndShutdownStillLoadsTheBlankPage() async throws {
        let harness = try HostHarness(files: [
            "index.html": """
                <html><body><script>window.seen={main:{}};addEventListener('message',()=>{window.seen.other={}})</script>
                <iframe src="zalo-app://other/other.html"></iframe>
                <script>setTimeout(()=>{location.href=URL.createObjectURL(new Blob(['<p>x'],{type:'text/html'}))},300)</script></body></html>
                """,
            "other.html": "<script>top.postMessage(1,'*')</script>",
        ])
        _ = try await harness.load(expecting: ["main"])
        try await Task.sleep(for: .seconds(1))
        let seen = await harness.host.evaluate("return window.seen || {}") as? [String: Any]
        #expect(seen?["main"] != nil && seen?["other"] == nil)
        #expect(harness.host.webView.url?.path() == "/index.html")
        #expect(EngineLog.shared.refusals.contains("navigation subframe"))
        #expect(EngineLog.shared.refusals.contains("navigation main frame"))
        harness.host.shutdown()
        for _ in 0..<100 where harness.host.webView.url?.absoluteString != "about:blank" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(harness.host.webView.url?.absoluteString == "about:blank")
    }

    @Test func schemes() throws {
        for text in ["http://a", "HTTPS://a", "https://a"] { #expect(NetworkProxy.isHTTP(try #require(URL(string: text)))) }
        for text in ["file:///a", "FILE:///a", "ftp://a", "data:,a", "ws://a", "zalo-app://local/a"] { #expect(!NetworkProxy.isHTTP(try #require(URL(string: text)))) }
        for text in ["ws://a", "WSS://a"] { #expect(NetworkProxy.isWebSocket(try #require(URL(string: text)))) }
        for text in ["http://a", "file:///a", "ftp://a"] { #expect(!NetworkProxy.isWebSocket(try #require(URL(string: text)))) }
    }

    @Test func networkBridgeDoesNotReadFiles() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("olaz-secret-\(UUID())")
        try Data("secret".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for url in [file.absoluteString, file.absoluteString.replacingOccurrences(of: "file:", with: "FILE:")] {
            let reply = await NetworkProxy(userAgent: "t").performHTTP(["url": url, "method": "GET"])
            #expect(reply["error"] != nil)
            #expect(reply["body"] == nil)
        }
        #expect(EngineLog.shared.refusals.contains("scheme http"))
    }

    /// Through the page. The URL changes between the shim's own scheme check and its use, so only Swift can refuse it.
    @Test func refusedSocketReportsErrorThenClose() async throws {
        let harness = try HostHarness(files: ["index.html": """
            <html><body><script>const ev=[];let n=0;
            const s=new WebSocket({toString:()=>n++?'ftp://x/':'wss://x/'});
            s.onerror=()=>ev.push('error');s.onclose=()=>{ev.push('close');window.seen={main:{url:s.url,events:ev.join()}}};
            </script></body></html>
            """])
        defer { harness.host.shutdown() }
        let seen = try await harness.load(expecting: ["main"])
        #expect(seen["main"]?["url"] as? String == "ftp://x/")
        #expect(seen["main"]?["events"] as? String == "error,close")
        #expect(EngineLog.shared.refusals.contains("scheme websocket"))
    }

    @Test func refusalsAreWrittenOnce() throws {
        EngineLog.shared.refused("test", "once")
        EngineLog.shared.refused("test", "once")
        EngineLog.shared.flush()
        let lines = try String(contentsOf: EngineLog.shared.url, encoding: .utf8).split(separator: "\n")
        #expect(lines.filter { $0.hasSuffix("refused: test once") }.count == 1)
    }

    @Test func inspector() {
        #expect(OfficialClientHost.inspectable(debugBuild: true, environment: [:]))
        #expect(OfficialClientHost.inspectable(debugBuild: true, environment: ["OLAZ_INSPECT": "0"]))
        #expect(!OfficialClientHost.inspectable(debugBuild: false, environment: [:]))
        #expect(OfficialClientHost.inspectable(debugBuild: false, environment: ["OLAZ_INSPECT": "1"]))
        #expect(!OfficialClientHost.inspectable(debugBuild: false, environment: ["OLAZ_INSPECT": "0"]))
    }
}
