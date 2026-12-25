import Foundation

struct HistoryEntry {
    let id: Int64
    let at: Date
    let app: String
    let title: String
    let text: String
    var by: String? = nil
}
enum HistoryNames { static func app(_ app: String) -> String { app } }
enum BacktapeActivity { static func name(_ name: String) -> String { name } }
enum AppLocalization { static let locale = Locale(identifier: "en_US") }
enum LocalChoice: Equatable { case apple, downloaded }
enum SensesLocalModel { static let current: LocalChoice? = .downloaded }
@MainActor final class BacktapeModel {
    static let shared = BacktapeModel()
    var prompts: [String] = []
    func respond(to text: String, instructions: String) async -> String? {
        prompts.append(text)
        return "A day\nA summary."
    }
}
final class AppLog {
    static let shared = AppLog()
    func add(_ area: String, _ message: String) {}
}
