import Foundation

/// Explicit user-initiated intelligence only. Every line retains a stable
/// source turn ID and timestamp; no text is inferred from audio gaps.
public enum MeetingEvidenceContext {
    private static func rows(_ document: MeetingDocument) -> [(id: Int, text: String)] {
        document.turns.map { turn in
            let body = turn.isGap ? "[audio/transcript gap]" : turn.text
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            return (turn.index, "[T\(turn.index)] [\(turn.timestampLabel)] \(turn.speakerName): \(body)")
        }
    }

    public static func chunks(document: MeetingDocument, characterBudget: Int = 24_000) -> [String] {
        let limit = max(256, characterBudget)
        var result: [String] = []
        var current = ""
        for row in rows(document) {
            // Never silently drop oversized source turns. Repeat the same ID
            // for continuation fragments, preserving the evidence identity.
            var rest = row.text[...]
            while !rest.isEmpty {
                let prefix = "[T\(row.id)] "
                let fragment = String(rest.prefix(limit - prefix.count))
                rest = rest.dropFirst(fragment.count)
                let piece = fragment.hasPrefix("[T") ? fragment : prefix + fragment
                if !current.isEmpty, current.count + 1 + piece.count > limit {
                    result.append(current)
                    current = ""
                }
                current += (current.isEmpty ? "" : "\n") + piece
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    public static func relevant(document: MeetingDocument, question: String,
                                characterBudget: Int = 24_000) -> String {
        let limit = max(256, characterBudget)
        let all = rows(document)
        let total = all.reduce(0) { $0 + $1.text.count + 1 }
        if total <= limit { return all.map(\.text).joined(separator: "\n") }
        let questionParts = question.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let terms: Set<String> = Set(questionParts.filter { $0.count > 2 }.map { String($0) })
        var scored: [(index: Int, score: Int)] = []
        for (index, row) in all.enumerated() {
            let parts = row.text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            let words: Set<String> = Set(parts.map { String($0) })
            scored.append((index: index, score: terms.intersection(words).count))
        }
        scored.sort { a, b in a.score == b.score ? a.index > b.index : a.score > b.score }
        var used = 0
        var chosen: [Int] = []
        for item in scored {
            let length = all[item.index].text.count + 1
            if used + length <= limit - 128 {
                chosen.append(item.index)
                used += length
            }
        }
        return "Retrieved \(chosen.count) of \(all.count) turns; this is not the complete transcript.\n"
            + chosen.sorted().map { all[$0].text }.joined(separator: "\n")
    }
}
