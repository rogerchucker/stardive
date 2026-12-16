import StardiveProtocol
import XCTest
@testable import ActionModels

final class ModelChoiceTests: XCTestCase {
    private let request = ModelRequest(
        instruction: "open Maps",
        observation: Observation(jpeg: Data([0xff, 0xd8]), width: 440, height: 956, elements: [])
    )

    func testNewInstallSendsAstraHighToOpenRouterWithVisionAndStreaming() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let choice = try XCTUnwrap(ModelChoice.saved(in: defaults))
        XCTAssertEqual(choice, .astraHigh)
        let model = try XCTUnwrap(choice.makeModel(key: { provider in
            XCTAssertEqual(provider, .openrouter)
            return "test-token"
        }) as? ChatCompletionsActionModel)
        let post = try model.makeURLRequest(for: request)
        XCTAssertEqual(post.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(post.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "openai/gpt-6.3-astra")
        XCTAssertNil(body["models"])
        XCTAssertEqual(body["reasoning"] as? [String: String], ["effort": "high"])
        XCTAssertEqual(body["provider"] as? [String: Bool], ["require_parameters": true])
        XCTAssertEqual(body["stream"] as? Bool, true)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(parts.last?["type"] as? String, "image_url")
        XCTAssertFalse(String(describing: model.configuration).contains("test-token"))
    }

    func testSavedChoiceSurvivesRelaunchAndUnknownIDRequiresReselection() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for choice in ModelChoice.allCases {
            choice.save(in: defaults)
            XCTAssertEqual(ModelChoice.saved(in: defaults), choice)
            XCTAssertEqual(defaults.string(forKey: ModelChoice.preferenceKey), choice.rawValue)
        }
        defaults.set("future-choice", forKey: ModelChoice.preferenceKey)
        XCTAssertNil(ModelChoice.saved(in: defaults))
        XCTAssertEqual(defaults.string(forKey: ModelChoice.preferenceKey), "future-choice")
    }

    func testMissingKeyNeverSelectsAnotherProvider() {
        for choice in ModelChoice.allCases {
            for missing in choice.providers {
                XCTAssertThrowsError(try choice.makeModel(key: { $0 == missing ? "  " : "other-key" })) {
                    XCTAssertEqual(($0 as? ModelChoice.MissingKey)?.provider, missing)
                }
            }
        }
    }

    func testOnlyExplicitFallbackChoicesBuildTwoModels() throws {
        for choice in ModelChoice.allCases {
            var routes: [String] = []
            let model = try choice.makeModel(key: { $0.rawValue }, decorate: {
                routes.append($0.configuration.model)
                if choice != .astraHigh { XCTAssertNil($0.configuration.extraBody["reasoning"]) }
                return $0
            })
            let paired = choice == .deepSeekThenTerra || choice == .inklingThenTerra
            XCTAssertEqual(routes.count, paired ? 2 : 1)
            XCTAssertEqual(model is FallbackActionModel, paired)
            if paired { XCTAssertEqual(routes.last, "openai/gpt-6.1-terra") }
        }
    }

    func testUnavailableAstraPropagatesError() async throws {
        StubURLProtocol.script(.init(status: 404, chunks: [Data(#"{"error":{"message":"No matching route"}}"#.utf8)]))
        let model = try ModelChoice.astraHigh.makeModel(key: { _ in "test-only" }, decorate: {
            ChatCompletionsActionModel($0.configuration, session: StubURLProtocol.session())
        })
        do {
            for try await _ in model.actions(for: request) { XCTFail("Unexpected model output") }
            XCTFail("Expected the selected model to fail")
        } catch {
            XCTAssertEqual(error as? ActionModelError, .http(status: 404, message: "No matching route"))
        }
    }
}
