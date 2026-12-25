import PiSwiftAgent
import PiSwiftAI
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class VoiceCarriedMessagesTests: XCTestCase {
    func testLongVoiceHistoryKeepsToolResultsPairedInTheNextRequest() async throws {
        let server = try FakeCompletions(replies: [FakeCompletions.text("Continued.")])
        let model = Model(id: "context-fixture", name: "Context fixture", api: .openAICompletions,
                          provider: "poki-custom", baseUrl: "http://127.0.0.1:\(server.port)/v1",
                          reasoning: false, input: [.text],
                          cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                          contextWindow: 200_000, maxTokens: 100)
        func assistant(_ content: [ContentBlock], reason: StopReason) -> AgentMessage {
            .assistant(AssistantMessage(content: content, api: model.api, provider: model.provider,
                                        model: model.id,
                                        usage: Usage(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0),
                                        stopReason: reason))
        }
        var history: [AgentMessage] = [.user(UserMessage(content: .text("Read all pages.")))]
        let calls = (1...25).map { PiSwiftAI.ToolCall(id: "page-\($0)", name: "look", arguments: [:]) }
        history.append(assistant(calls.map { .toolCall($0) }, reason: .toolUse))
        for step in 1...25 {
            history.append(.toolResult(ToolResultMessage(toolCallId: "page-\(step)", toolName: "look",
                                                        content: [.text(TextContent(text: "Page \(step)"))], isError: false)))
        }
        history.append(assistant([.text(TextContent(text: "Finished reading."))], reason: .stop))
        let carried = VoiceLocalExecutor.sanitizedCarriedMessages(history, model: model)
        XCTAssertLessThanOrEqual(carried.count, 24)
        let loop = PiLoop(provider: .custom, model: model, tools: [], carrying: carried) { _ in
            XCTFail("This continuation must not operate the phone")
            return PokiCore.ToolAnswer(text: "Unexpected tool", jpeg: nil, isError: true)
        }
        let outcome = await loop.run("Continue from the last page.", instructions: "Reply briefly.", maxTurns: 1) { _ in }
        XCTAssertEqual(outcome, .done)
        let request = try XCTUnwrap(server.requests.first)
        let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
        var callIDs: Set<String> = []
        for message in messages {
            for call in message["tool_calls"] as? [[String: Any]] ?? [] {
                callIDs.insert(try XCTUnwrap(call["id"] as? String))
            }
            if message["role"] as? String == "tool" {
                let id = try XCTUnwrap(message["tool_call_id"] as? String)
                XCTAssertTrue(callIDs.remove(id) != nil, "Orphan tool result \(id) in the actual model request")
            }
        }
        XCTAssertTrue(callIDs.isEmpty, "Retained tool calls must keep their results")
        XCTAssertTrue(messages.contains { $0["content"] as? String == "Finished reading." },
                      "Dropping an oversized tool batch must preserve its completed summary")
    }
}
