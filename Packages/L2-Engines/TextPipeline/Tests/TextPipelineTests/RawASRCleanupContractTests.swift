import XCTest
import SuperflowKernel
import SuperflowPorts
import SuperflowTextCleanup
@testable import SuperflowTextPipeline

private actor RawInputCleaner: TextCleaner {
    private(set) var inputs: [String] = []
    var isReady: Bool { true }
    func countTokens(_ text: String) async -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
    func clean(_ text: String, options: CleanOptions) async throws -> CleanResult {
        inputs.append(text)
        return CleanResult(text: text, tokensIn: 10, tokensOut: 10,
                           hitTokenCap: false, latencyMs: 0)
    }
}

final class RawASRCleanupContractTests: XCTestCase {
    func testNormalizationOccursOnlyAfterModel() async {
        let cleaner = RawInputCleaner()
        var settings = AppSettings.default
        settings.cleanupEnabled = true
        let pipeline = TextPipelineBuilder.make(settings: settings,
            dependencies: TextPipelineDependencies(cleaner: CleanupService(cleaner: cleaner)))
        let raw = "use gpt six astra and send twenty three files um"
        let result = await pipeline.run(raw, context: TextContext(settings: settings))
        let inputs = await cleaner.inputs
        XCTAssertEqual(inputs, [raw])
        XCTAssertEqual(result.timings.first?.id, "cleanup")
        XCTAssertTrue(result.text.contains("GPT-6 Astra"), result.text)
        XCTAssertFalse(result.text.contains("files um"), result.text)
    }
}
