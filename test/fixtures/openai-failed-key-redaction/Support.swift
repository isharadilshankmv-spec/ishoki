import Foundation
enum PiLoop { static func isFastNoThinkingOpenAIModel(_ model:String)->Bool { true } }
enum PokiCore { struct ToolAnswer { var text:String; var jpeg:Data?; var isError:Bool }; static let screenHistoryRevokedMessage = "revoked" }
enum HistoryCapture { static let agentQueryRevision:UInt64 = 1 }
struct ToolCall { var id:String; var name:String; var arguments:String }
struct ToolSpec { var name:String; var description:String; var schema:[String:Any] }
struct ModelTurn { enum Ending {case done,tools,again,refused,cutOff}; var texts:[String]; var calls:[ToolCall]; var ending:Ending }
@MainActor protocol ModelClient:AnyObject {}
struct ModelFailure:LocalizedError { var errorDescription:String? }
enum AppLocalization { static func text(_ resource:LocalizedStringResource)->String { String(localized:resource) } }
enum ModelKeys { static let selectedModelName = "fixture" }
func postJSON(_ url:URL,headers:[String:String],body:[String:Any],key:String,provider:String) async throws -> (Int,[String:Any]?,Data) {
 let object:[String:Any] = ["status":"failed","error":["message":"Rejected credential \(key)"]]
 return (200,object,try JSONSerialization.data(withJSONObject:object))
}
