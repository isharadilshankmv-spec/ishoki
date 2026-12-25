import Foundation
@main struct Check {
 static func main() throws {
  let folder = URL(fileURLWithPath: CommandLine.arguments[1]); let file = folder.appendingPathComponent("pairing.plist")
  let data = Data("synthetic pairing fixture".utf8); try data.write(to:file)
  let suite = UUID().uuidString; let defaults = UserDefaults(suiteName:suite)!; defer { defaults.removePersistentDomain(forName:suite) }
  let storage = PokiStorage(defaults:defaults, pairingFileURL:file, keychainService:"fixture")
  for _ in 0..<3 { SetupVault.mirrorPairingFromContainerInBackground(storage:storage); SetupVault.ioQueue.sync {} }
  precondition(Keychain.writes == 2, "Failed mirror was incorrectly cached")
  precondition(Keychain.kept == data)
  print("PASS: setup-mirror-retry")
 }
}
