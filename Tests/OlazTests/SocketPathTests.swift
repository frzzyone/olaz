import Testing
@testable import Olaz

/// `sun_path` holds 104 bytes with the terminator: a longer path is refused, not copied past the end.
@Suite struct SocketPathTests {
    @Test(arguments: [103, 104, 105, 200])
    func aTooLongPathIsRefused(_ length: Int) {
        let path = "/" + String(repeating: "a", count: length - 1)
        #expect(FingerprintProxy.Connection(path: path) == nil)
    }
}
