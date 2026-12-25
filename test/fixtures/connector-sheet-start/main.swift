import Foundation
@main struct Check {
 @MainActor static func main() async throws {
  let modes:[ASWebAuthenticationSession.Mode] = [.callbackBeforeFalse,.backgroundBeforeFalse,.callbackAfterFalse,.falseWithoutCallback,.success,.cancel]
  for mode in modes {
   ASWebAuthenticationSession.mode=mode
   let sheet=MCPSignInSheet();var finished=false
   let task=Task { () -> URL? in
    defer {finished=true}
    do {return try await sheet.present(URL(string:"https://fixture.invalid/auth")!)} catch {return nil}
   }
   try await Task.sleep(nanoseconds:100_000_000)
   let beforeCancel=finished
   sheet.cancel()
   let callback=await task.value
   if mode == .success {precondition(callback?.scheme=="poki")} else {precondition(callback==nil)}
   precondition(beforeCancel == (mode != .cancel),"Presentation did not finish at the right boundary")
   // A delayed or repeated callback must not resume again after the task returned.
   try await Task.sleep(nanoseconds:50_000_000)
  }
  print("PASS: connector-sheet-start")
 }
}
