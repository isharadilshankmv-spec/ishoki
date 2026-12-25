import Foundation

struct PokiStorage { let defaults: UserDefaults; static let live = PokiStorage(defaults: .standard) }
enum Keychain {
    static func read(_ account: String, storage: PokiStorage) throws -> Data? { nil }
    static func write(_ data: Data, account: String, storage: PokiStorage) throws {}
    static func delete(_ account: String, storage: PokiStorage) {}
}
