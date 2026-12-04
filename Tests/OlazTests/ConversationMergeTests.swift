import Foundation
import Testing
@testable import Olaz

/// The list arrives as deltas: a delta that moves no row is patched in where the rows sit; anything else sorts again.
@MainActor
struct ConversationMergeTests {
    typealias Summary = ZaloEngine.ConversationSummary

    private func row(_ id: String, _ name: String, ts: Double, pinned: Bool = false, unread: Int = 0, text: String = "") -> [String: Any] {
        ["id": id, "name": name, "pinned": pinned, "unread": unread, "preview": ["text": text, "ts": ts]]
    }

    private func summary(_ id: String, _ name: String, ts: Double, pinned: Bool = false, unread: Int = 0) -> Summary {
        Summary(id: id, isGroup: false, name: name, avatar: nil, pinned: pinned, members: 0, unread: unread,
                preview: .init(text: "", date: Date(timeIntervalSince1970: ts), fromMe: false))
    }

    @Test func deltasKeepTheListInOrder() {
        let engine = ZaloEngine()
        func post(_ rows: [[String: Any]], removed: [String] = [], reset: Bool = false) {
            engine.handle(state: ["page": "main", "conversations": rows, "removed": removed, "reset": reset])
        }
        var ids: [String] { engine.conversations.map(\.id) }
        post([row("a", "An", ts: 300), row("b", "Bình", ts: 200), row("c", "Chi", ts: 100)], reset: true)
        #expect(ids == ["a", "b", "c"])
        // In place, twice in a row.
        post([row("b", "Bình", ts: 200, unread: 3, text: "hi")])
        #expect(ids == ["a", "b", "c"] && engine.conversations[1].unread == 3)
        post([row("b", "Bình", ts: 200, unread: 0, text: "hi")])
        #expect(ids == ["a", "b", "c"] && engine.conversations[1].unread == 0)
        // Moves: a newer message, a pin, a name.
        post([row("c", "Chi", ts: 400)])
        #expect(ids == ["c", "a", "b"])
        post([row("b", "Bình", ts: 200, pinned: true)])
        #expect(ids == ["b", "c", "a"])
        post([row("x", "Zed", ts: 50), row("y", "Yến", ts: 50)])
        #expect(ids == ["b", "c", "a", "y", "x"])
        post([row("x", "Ánh", ts: 50)])
        #expect(ids == ["b", "c", "a", "x", "y"])
        // Comes and goes.
        post([row("d", "Dung", ts: 350)])
        #expect(ids == ["b", "c", "d", "a", "x", "y"])
        post([], removed: ["c", "nope"])
        #expect(ids == ["b", "d", "a", "x", "y"])
        // The index followed every step: a later in-place delta lands on the right row.
        post([row("a", "An", ts: 300, unread: 1)])
        #expect(ids == ["b", "d", "a", "x", "y"] && engine.conversations[2].unread == 1)
    }

    /// Only a delta that moves nothing skips the sort.
    @Test func onlyRowsThatStayArePatched() {
        let list = [summary("a", "An", ts: 300), summary("b", "Bình", ts: 200)]
        let old = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        let unread = summary("b", "Bình", ts: 200, unread: 2)
        #expect(ZaloEngine.patched(list, old: old, changed: ["b": unread]) == [list[0], unread])
        #expect(ZaloEngine.patched(list, old: old, changed: ["b": summary("b", "Bình", ts: 400)]) == nil)
        #expect(ZaloEngine.patched(list, old: old, changed: ["b": summary("b", "Bình", ts: 200, pinned: true)]) == nil)
        #expect(ZaloEngine.patched(list, old: old, changed: ["b": summary("b", "Ba", ts: 200)]) == nil)
        #expect(ZaloEngine.patched(list, old: old, changed: ["c": summary("c", "Chi", ts: 100)]) == nil)
    }
}
