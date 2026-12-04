import AppKit
import SwiftUI
import Testing
@testable import Olaz

/// Cards take the size they will keep from the first draw, so the chat does not move when their details come.
@Suite(.serialized) @MainActor struct CardSizeTests {
    private func height(_ view: some View, _ engine: ZaloEngine) -> CGFloat {
        NSHostingView(rootView: view.environment(engine).environment(ShellModel())).fittingSize.height
    }

    /// Waiting for its details, a poll card is as tall as the smallest card they can make: it only grows.
    @Test func aLoadingPollHoldsTheSmallestCardsHeight() throws {
        let engine = ZaloEngine()
        let info = ChatMessage.PollInfo(question: "Ăn gì?", pollId: "p1", conversationId: "g1")
        let message = ChatMessage(id: "1", conversationId: "g1", senderId: "u", senderName: "An", senderAvatar: nil, isMine: false, kind: .poll(info),
                                  text: "", date: Date(timeIntervalSince1970: 1.7e9), status: .sent, quote: nil, reactions: [], isE2EE: false)
        let loading = height(PollMessageView(poll: info, message: message), engine)
        engine.polls.details["p1"] = try #require(PollDetail(json: ["id": "p1", "question": "Ăn gì?",
                                                                     "options": [["id": "1", "content": "Phở"], ["id": "2", "content": "Bún"]]]))
        let smallest = height(PollMessageView(poll: info, message: message), engine)
        #expect(loading <= smallest && loading > smallest - 4, "\(loading) vs \(smallest)")
    }

    /// The suggested stickers keep their row while the list is asked for.
    @Test func theStickerStripHoldsItsRowWhileLoading() {
        #expect(height(StickerSuggestionStrip(), ZaloEngine()) == 64)
    }

    /// My own contact card has no footer from the first draw, not only once the adapter has answered.
    @Test func myOwnContactCardHasNoFooterFromTheStart() {
        let engine = ZaloEngine()
        engine.handle(state: ["page": "main", "user": ["userId": "100", "displayName": "Me"]])
        let mine = height(ContactCardView(card: .init(name: "Me", uid: "100")), engine)
        let other = height(ContactCardView(card: .init(name: "An", uid: "200")), engine)
        #expect(mine < other)
    }
}
