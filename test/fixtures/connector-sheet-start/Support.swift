import Foundation
typealias ASPresentationAnchor = NSObject
protocol ASWebAuthenticationPresentationContextProviding:AnyObject {func presentationAnchor(for session:ASWebAuthenticationSession)->ASPresentationAnchor}
struct ASWebAuthenticationSessionError:Error { enum Code {case canceledLogin}; let code:Code }
enum MCPConnectorError:Error {case cancelled}
class UIWindowScene:NSObject {var keyWindow:ASPresentationAnchor? {nil}}
class UIApplication {static let shared = UIApplication(); var connectedScenes:[NSObject] {[]}}
final class ASWebAuthenticationSession {
 enum Mode {case callbackBeforeFalse, callbackAfterFalse, falseWithoutCallback, success, cancel, backgroundBeforeFalse}
 static var mode:Mode = .falseWithoutCallback
 enum Callback {case customScheme(String)}
 weak var presentationContextProvider:(any ASWebAuthenticationPresentationContextProviding)?
 var prefersEphemeralWebBrowserSession = false
 let completion:(URL?,Error?)->Void
 init(url:URL,callback:Callback,completionHandler:@escaping(URL?,Error?)->Void){completion=completionHandler}
 func start()->Bool {
  let error=MCPConnectorError.cancelled
  switch Self.mode {
  case .callbackBeforeFalse: completion(nil,error);return false
  case .backgroundBeforeFalse: DispatchQueue.global().sync {completion(nil,error)};return false
  case .callbackAfterFalse: DispatchQueue.main.asyncAfter(deadline:.now()+0.03) {self.completion(nil,error)};return false
  case .falseWithoutCallback: return false
  case .success: completion(URL(string:"poki://connector/callback?code=fixture"),nil);return true
  case .cancel: return true
  }
 }
 func cancel(){completion(nil,MCPConnectorError.cancelled)}
}
