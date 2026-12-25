import Foundation

@main struct Check {
    @MainActor static func main() async {
        for count in [1, 14, 15, 28, 100] {
            BacktapeModel.shared.prompts = []
            let entries = (0..<count).map { i in
                HistoryEntry(id: Int64(i), at: Date(timeIntervalSince1970: Double(i)), app: "Notes", title: "", text: "READ_\(i)_END")
            }
            let note = await BacktapeWriter.write(entries)
            precondition(note != nil)
            let prompt = BacktapeModel.shared.prompts.last ?? ""
            precondition(prompt.contains("READ_0_END"), "First read omitted")
            precondition(prompt.contains("READ_\(count - 1)_END"), "Latest read omitted for \(count) entries")
            precondition(prompt.components(separatedBy: "READ_").count - 1 == min(count, 14))
        }
        print("PASS: backtape-sampling")
    }
}
