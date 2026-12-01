import XCTest
import SuperflowKernel
import SuperflowPorts
@testable import SuperflowTextCleanup

final class RawOrderedIntentTests: XCTestCase {
    func testNumberedIntentWithNaturalIntroductionAndQuantities() {
        let input = "I have three tasks. One, fix the bug. Two, run 20 tests. Three, ship it."
        let output = SpokenEnumerationShaper.explicitCardinals(input)
        XCTAssertEqual(output, "I have three tasks.\n1. fix the bug.\n2. run 20 tests.\n3. ship it.")
    }

    func testModelBulletsKeepExplicitNumberedIntent() {
        let source = "one fix the bug two run tests three ship it"
        let model = "- Fix the bug\n- Run tests\n- Ship it"
        XCTAssertEqual(SpokenEnumerationShaper.restoreOrderedIntent(source: source, output: model),
                       "1. Fix the bug\n2. Run tests\n3. Ship it")
    }

    func testUncertainOrIncompleteListsAreNotRewritten() {
        let prose = "I bought one apple two oranges"
        let model = "- One apple\n- Two oranges"
        XCTAssertEqual(SpokenEnumerationShaper.restoreOrderedIntent(source: prose, output: model), model)
        let incomplete = "- Fix the bug\n- Run tests"
        XCTAssertEqual(SpokenEnumerationShaper.restoreOrderedIntent(
            source: "one fix the bug two run tests three ship it", output: incomplete), incomplete)
    }

    func testGuardAcceptsSpokenOrderedMarkersAsLayout() {
        let input = "one fix the bug two run tests three ship it"
        let result = CleanResult(text: "1. Fix the bug\n2. Run tests\n3. Ship it",
                                 tokensIn: 12, tokensOut: 14, hitTokenCap: false, latencyMs: 0)
        XCTAssertNil(CleanGuard.verify(input: input, protected: Protected(), result: result, cap: 64))
    }
}
