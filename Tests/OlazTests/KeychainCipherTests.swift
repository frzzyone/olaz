import Foundation
import Testing
@testable import Olaz

/// A keychain read waits for as long as macOS asks the user about it (after every new build): the window must not freeze meanwhile,
/// and two requests that find no key must not make two.
@MainActor
@Suite struct KeychainCipherTests {
    /// A keychain in memory that can be made to wait, as the real one does while it asks.
    private final class Fake: @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var stored: [String: Data] = [:], _writes = 0, _onMain = false
        let waits: Bool, fails: Bool
        init(waits: Bool = false, fails: Bool = false) { (self.waits, self.fails) = (waits, fails) }
        var writes: Int { lock.withLock { _writes } }
        var onMain: Bool { lock.withLock { _onMain } }
        var cipher: KeychainCipher {
            KeychainCipher(read: { account in
                self.lock.withLock { self._onMain = self._onMain || Thread.isMainThread }
                if self.waits { _ = self.gate.wait(timeout: .now() + 5) }
                Thread.sleep(forTimeInterval: 0.002)
                if self.fails { return .failed(errSecAuthFailed) }
                return self.lock.withLock { self.stored[account].map(Keychain.Lookup.found) ?? .notFound }
            }, write: { account, data in self.lock.withLock { self.stored[account] = data; self._writes += 1 } })
        }
    }

    @Test func whatIsSealedOpensAgain() async throws {
        let fake = Fake()
        let items = [Data("a".utf8), Data(count: 100)]
        let sealed = try await fake.cipher.encrypt(identifier: "ID", items: items)
        #expect(sealed.allSatisfy { $0.first == 0x49 })
        #expect(try await fake.cipher.decrypt(identifier: "id", items: sealed) == items)
        #expect(fake.writes == 1)
    }

    @Test func theMainThreadIsFreeWhileTheKeychainAsks() async throws {
        let fake = Fake(waits: true)
        let sealing = Task { try await fake.cipher.encrypt(identifier: "x", items: [Data("a".utf8)]) }
        let began = Date.now
        try await Task.sleep(for: .milliseconds(50))
        #expect(Date.now.timeIntervalSince(began) < 2, "the main thread went on")
        fake.gate.signal()
        _ = try await sealing.value
        #expect(!fake.onMain)
    }

    @Test func requestsThatFindNoKeyMakeOne() async throws {
        let fake = Fake(), cipher = fake.cipher
        let requests = (0..<40).map { _ in Task.detached { try await cipher.encrypt(identifier: "x", items: [Data("a".utf8)]) } }
        var sealed: [Data] = []
        for request in requests { sealed += try await request.value }
        #expect(fake.writes == 1)
        #expect(try await cipher.decrypt(identifier: "x", items: sealed) == Array(repeating: Data("a".utf8), count: 40))
    }

    @Test func aKeyThatCannotBeReadIsNotReplaced() async {
        let fake = Fake(fails: true)
        await #expect(throws: (any Error).self) { _ = try await fake.cipher.encrypt(identifier: "x", items: [Data("a".utf8)]) }
        #expect(fake.writes == 0)
    }
}
