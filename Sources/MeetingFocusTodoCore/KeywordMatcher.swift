import Foundation

public struct KeywordMatch: Equatable, Sendable {
    public let keyword: String
    public let range: Range<String.Index>

    public init(keyword: String, range: Range<String.Index>) {
        self.keyword = keyword
        self.range = range
    }
}

public enum KeywordMatcher {
    private static let leadingTrimScalars = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "，,：:。.、；;！!？?-—~"))

    private static let trailingStopConnectorScalars = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "，,：:。.、；;！!？?-—~"))

    /// Finds the earliest trigger keyword match in `text` (from `searchStart`), breaking ties by longest keyword.
    public static func findFirstMatch(
        in text: String,
        keywords: [String],
        from searchStart: String.Index? = nil
    ) -> KeywordMatch? {
        let start = searchStart ?? text.startIndex
        guard start < text.endIndex else { return nil }

        let validKeywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !validKeywords.isEmpty else { return nil }

        var bestMatch: KeywordMatch?

        for keyword in validKeywords {
            guard let range = text.range(
                of: keyword,
                options: [.caseInsensitive],
                range: start..<text.endIndex
            ) else {
                continue
            }

            if let currentBest = bestMatch {
                if range.lowerBound < currentBest.range.lowerBound {
                    bestMatch = KeywordMatch(keyword: keyword, range: range)
                } else if range.lowerBound == currentBest.range.lowerBound,
                          keyword.count > currentBest.keyword.count {
                    bestMatch = KeywordMatch(keyword: keyword, range: range)
                }
            } else {
                bestMatch = KeywordMatch(keyword: keyword, range: range)
            }
        }

        return bestMatch
    }

    /// Finds all non-overlapping occurrences of `keyword` in `text` (case-insensitive).
    public static func allRanges(of keyword: String, in text: String) -> [Range<String.Index>] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return [] }

        var ranges: [Range<String.Index>] = []
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of: trimmed, options: [.caseInsensitive], range: cursor..<text.endIndex) {
            ranges.append(range)
            cursor = range.upperBound
        }
        return ranges
    }

    /// Finds the longest trigger keyword anchored at the first non-punctuation/whitespace character
    /// at or after `searchStart`, returning `nil` if other text precedes any keyword.
    public static func findLeadingMatch(
        in text: String,
        keywords: [String],
        from searchStart: String.Index
    ) -> KeywordMatch? {
        var contentStart = searchStart
        while contentStart < text.endIndex {
            let char = text[contentStart]
            if char.unicodeScalars.allSatisfy({ leadingTrimScalars.contains($0) }) {
                contentStart = text.index(after: contentStart)
            } else {
                break
            }
        }
        guard contentStart < text.endIndex else { return nil }

        let validKeywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !validKeywords.isEmpty else { return nil }

        var bestMatch: KeywordMatch?
        for keyword in validKeywords {
            guard let range = text.range(
                of: keyword,
                options: [.caseInsensitive, .anchored],
                range: contentStart..<text.endIndex
            ) else {
                continue
            }
            if let currentBest = bestMatch {
                if keyword.count > currentBest.keyword.count {
                    bestMatch = KeywordMatch(keyword: keyword, range: range)
                }
            } else {
                bestMatch = KeywordMatch(keyword: keyword, range: range)
            }
        }
        return bestMatch
    }

    /// Cleans leading/trailing whitespace and leading connector punctuation after a trigger keyword.
    public static func cleanCapturedContent(_ rawText: String) -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let char = trimmed[index]
            let allLeadingTrimmable = char.unicodeScalars.allSatisfy { leadingTrimScalars.contains($0) }
            if allLeadingTrimmable {
                index = trimmed.index(after: index)
            } else {
                break
            }
        }

        return String(trimmed[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Trims trailing connector punctuation immediately preceding a stop keyword.
    public static func trimTrailingStopConnectors(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            let char = text[prev]
            let isConnector = char.unicodeScalars.allSatisfy { trailingStopConnectorScalars.contains($0) }
            if isConnector {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns `true` when the trailing non-punctuation text ends with a strict prefix of any
    /// configured trigger keyword (e.g. "特", "特别", "记一"), used to speculatively pre-warm
    /// the ephemeral speaker helper before the full keyword completes.
    public static func endsWithTriggerPrefix(in text: String, keywords: [String]) -> Bool {
        let cleaned = trimTrailingStopConnectors(text).lowercased()
        guard !cleaned.isEmpty else { return false }

        let validKeywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { $0.count >= 2 }
        guard !validKeywords.isEmpty else { return false }

        // If the text already ends with a complete keyword, no speculative prefix hint is needed
        if validKeywords.contains(where: { cleaned.hasSuffix($0) }) {
            return false
        }

        for keyword in validKeywords {
            var prefixEnd = keyword.index(after: keyword.startIndex)
            while prefixEnd < keyword.endIndex {
                if cleaned.hasSuffix(keyword[..<prefixEnd]) {
                    return true
                }
                prefixEnd = keyword.index(after: prefixEnd)
            }
        }
        return false
    }
}
