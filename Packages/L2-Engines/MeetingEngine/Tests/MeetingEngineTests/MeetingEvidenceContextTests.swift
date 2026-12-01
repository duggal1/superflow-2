import Foundation
import XCTest
import SuperflowKernel
@testable import SuperflowMeetingEngine

final class MeetingEvidenceContextTests: XCTestCase {
    func testChunksPreserveAllTurnIDsAndRespectBudget() {
        let turns = (0..<100).map { index in
            MeetingTurn(index: index, speakerID: "self", speakerName: "You",
                startMs: index * 1000, endMs: (index + 1) * 1000,
                text: String(repeating: "note ", count: 30), rawText: "note", source: .mic)
        }
        let doc = MeetingDocument(sessionID: SessionID("test"), title: "Test", startedAt: Date(),
            endedAt: nil, durationMs: 100_000, speakers: [], turns: turns)
        let chunks = MeetingEvidenceContext.chunks(document: doc, characterBudget: 512)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 512 })
        let joined = chunks.joined(separator: "\n")
        for index in 0..<100 { XCTAssertTrue(joined.contains("[T\(index)]")) }
        XCTAssertTrue(MeetingEvidenceContext.relevant(document: doc, question: "note",
            characterBudget: 512).contains("not the complete transcript"))
    }
}
