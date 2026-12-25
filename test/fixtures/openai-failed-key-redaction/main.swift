import Foundation
@main struct Check {
 @MainActor static func main() async {
  let key = "synthetic-secret-123"
  let client = OpenAIClient(key:key,model:"fixture")
  do { _ = try await client.next(instructions:"",tools:[]); preconditionFailure("Failure accepted") }
  catch { precondition(!error.localizedDescription.contains(key), "Key remained in user-facing error: \(error)") }
  print("PASS: openai-failed-key-redaction")
 }
}
