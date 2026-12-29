#if canImport(NyxPlayer)
@testable import NyxPlayer
#endif

final class MemoryIdentifierStore: IdentifierStore {
    private var value = ""
    var denyWrite = false

    func read() -> String { value }

    func write(_ value: String) throws {
        if denyWrite { throw PlayerError("Keychain write denied") }
        self.value = value
    }
}
