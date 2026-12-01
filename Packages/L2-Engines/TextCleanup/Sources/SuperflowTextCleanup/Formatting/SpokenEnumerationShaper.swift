import Foundation

/// Structural interpretation of explicitly enumerated speech. This is a
/// fallback for cases where S1-mini did not emit list markers itself. It does
/// not run on prose with ambiguous ordinal words.
public enum SpokenEnumerationShaper {
    private static let ordinals: [String] = [
        "first", "second", "third", "fourth", "fifth", "sixth",
        "seventh", "eighth", "ninth", "tenth",
    ]
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w])(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)(?=\s|[:,])"#)

    public static func apply(_ text: String) -> String {
        let fence = String(repeating: "\u{60}", count: 3)
        guard !text.contains(fence), !text.contains("~~~") else { return text }
        return text.components(separatedBy: "\n").map(shapeLine).joined(separator: "\n")
    }

    /// Cardinal markers require punctuation, an explicit label, or an
    /// imperative item after an unpunctuated number. Never interpret quantities
    /// like "one apple, two oranges" as commands.
    private static let cardinalPattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w.])(?:(number|step|item|point)\s+)?(one|two|three|four|five|six|seven|eight|nine|ten|10|[1-9])(?:([.):,])\s*|\s+)(?=\p{L})"#)
    private static let cardinals = ["one", "two", "three", "four", "five", "six",
                                    "seven", "eight", "nine", "ten"]
    private static let actionWords: Set<String> = [
        "fix", "add", "remove", "delete", "update", "create", "build", "test",
        "run", "check", "review", "implement", "change", "make", "ensure",
        "open", "close", "send", "write", "read", "install", "ship", "deploy",
        "improve", "optimize", "keep", "use", "replace", "verify", "enable",
        "disable", "set", "move", "save", "merge", "push", "pull", "edit"
    ]

    public static func explicitCardinals(_ text: String) -> String {
        guard !text.contains(String(repeating: "\u{60}", count: 3)), !text.contains("~~~") else { return text }
        return text.components(separatedBy: "\n").map { line in
            let ns = line as NSString
            let candidates = cardinalPattern.matches(in: line, range: NSRange(location: 0, length: ns.length))
            // Only an actual marker starts an item. A quantity in the item is not a marker.
            let matches = candidates.filter { marker in
                if marker.range(at: 1).location != NSNotFound || marker.range(at: 3).location != NSNotFound { return true }
                let remainder = ns.substring(from: NSMaxRange(marker.range))
                let next = remainder.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
                return actionWords.contains(next)
            }
            guard matches.count >= 2, matches.count <= 10 else { return line }
            let intro = ns.substring(to: matches[0].range.location).trimmingCharacters(in: .whitespaces)
            guard intro.isEmpty || intro.hasSuffix(":") || (intro.hasSuffix(".") && matches.count >= 3) else { return line }
            var items: [String] = []
            for (index, marker) in matches.enumerated() {
                let token = ns.substring(with: marker.range(at: 2)).lowercased()
                let number = Int(token) ?? cardinals.firstIndex(of: token).map { $0 + 1 }
                guard number == index + 1 else { return line }
                let start = NSMaxRange(marker.range)
                let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
                let item = ns.substring(with: NSRange(location: start, length: end - start))
                    .trimmingCharacters(in: .whitespaces)
                guard let first = item.split(whereSeparator: \.isWhitespace).first else { return line }
                let labeled = marker.range(at: 1).location != NSNotFound
                let punctuated = marker.range(at: 3).location != NSNotFound
                guard labeled || punctuated || actionWords.contains(first.lowercased()) else { return line }
                items.append(item)
            }
            return (intro.isEmpty ? "" : intro + "\n") + items.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// S1-mini is trained to emit bullets rather than ordered lists. Recover
    /// explicitly spoken numbering after generation, without changing item text.
    public static func restoreOrderedIntent(source: String, output: String) -> String {
        let shaped = explicitCardinals(source)
        guard shaped != source else { return output }
        let ordered = try! NSRegularExpression(pattern: #"^\s*\d+[.)]\s+"#)
        let bullets = try! NSRegularExpression(pattern: #"^\s*[-*•]\s+"#)
        func marker(_ regex: NSRegularExpression, _ line: String) -> NSRange? {
            regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))?.range
        }
        let count = shaped.components(separatedBy: "\n").filter { marker(ordered, $0) != nil }.count
        let lines = output.components(separatedBy: "\n")
        let indices = lines.indices.filter { marker(bullets, lines[$0]) != nil }
        guard count >= 2, indices.count == count, let first = indices.first,
              indices == Array(first..<(first + count)) else { return output }
        var rendered = lines
        for (offset, index) in indices.enumerated() {
            guard let span = marker(bullets, lines[index]), let range = Range(span, in: lines[index]) else { return output }
            rendered[index] = "\(offset + 1). " + lines[index][range.upperBound...]
        }
        return rendered.joined(separator: "\n")
    }

    private static func shapeLine(_ line: String) -> String {
        guard !line.contains("1. ") && !line.contains("1) ") else { return line }
        let ns = line as NSString
        let markers = pattern.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard markers.count >= 2, markers.count <= 10 else { return line }
        if markers.count == 2, !markers.contains(where: { marker in
            let end = NSMaxRange(marker.range)
            return end < ns.length && [",", ":"].contains(ns.substring(with: NSRange(location: end, length: 1)))
        }) { return line }

        for (index, marker) in markers.enumerated() {
            guard ordinals.firstIndex(of: ns.substring(with: marker.range).lowercased()) == index else {
                return line
            }
        }
        let intro = ns.substring(to: markers[0].range.location).trimmingCharacters(in: .whitespaces)
        // A vague "first ... second ..." mid-sentence is not necessarily a list.
        let introAllowed = intro.isEmpty || intro.hasSuffix(":")
            || (markers.count >= 3 && intro.split(whereSeparator: \.isWhitespace).count <= 6)
        guard introAllowed else { return line }

        var items: [String] = []
        for (index, marker) in markers.enumerated() {
            let start = NSMaxRange(marker.range)
            let end = index + 1 < markers.count ? markers[index + 1].range.location : ns.length
            var item = ns.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if item.first == "," || item.first == ":" {
                item.removeFirst()
                item = item.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard item.split(whereSeparator: \.isWhitespace).count >= 2 else { return line }
            items.append(item)
        }
        let rendered = items.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return (intro.isEmpty ? "" : intro + "\n") + rendered.joined(separator: "\n")
    }
}
