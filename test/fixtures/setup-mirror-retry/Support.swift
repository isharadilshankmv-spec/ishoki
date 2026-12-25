import Foundation
struct PokiStorage { let defaults: UserDefaults; let pairingFileURL: URL; let keychainService: String
 static var live: PokiStorage { fatalError("Use fixture storage") }
}
enum Keychain {
 static var writes = 0; static var kept: Data?
 static func read(_ account: String, storage: PokiStorage) throws -> Data? { kept }
 static func write(_ data: Data, account: String, storage: PokiStorage) throws { writes += 1; if writes == 1 { throw NSError(domain:"fixture",code:1) }; kept = data }
 static func delete(_ account: String, storage: PokiStorage) {}
}
