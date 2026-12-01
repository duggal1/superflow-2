import XCTest
import SuperflowKernel
import SuperflowPorts
@testable import SuperflowTextCleanup

private actor RejectingCleaner: TextCleaner {
    private(set) var calls = 0
    var isReady: Bool { true }
    func countTokens(_ text: String) async -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
    func clean(_ text: String, options: CleanOptions) async throws -> CleanResult {
        calls += 1
        return CleanResult(text: "", tokensIn: 8, tokensOut: 0,
                           hitTokenCap: false, latencyMs: 0)
    }
}

final class SingleAttemptCleanupTests: XCTestCase {
    func testRejectedSpanDoesNotTriggerRecursiveInference() async {
        let cleaner = RejectingCleaner()
        let service = CleanupService(cleaner: cleaner, config: CleanupConfig(retryDepth: 3))
        let raw = "Please send the report. Do not delete the file."
        var settings = AppSettings.default
        settings.cleanupEnabled = true
        let result = await service.clean(raw, context: TextContext(settings: settings))
        let calls = await cleaner.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.text, raw)
        XCTAssertEqual(result.state, .fallback)
        XCTAssertEqual(result.chunks.first?.attempts, 1)
    }

    func testApplicationInputAndOutputCapsAreBounded() {
        let config = CleanupConfig(hardTokenCap: 2000, maxNewTokens: 2000)
        XCTAssertLessThanOrEqual(config.hardTokenCap, 800)
        XCTAssertLessThanOrEqual(config.maxNewTokens, 800)
    }
}
