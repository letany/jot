import Foundation
import Testing
@testable import MeetingFocusTodoCore

@Suite("KeywordMatcher Tests")
struct KeywordMatcherTests {
    @Test("Finds earliest trigger keyword in Chinese sentence")
    func findsEarliestKeyword() {
        let text = "我们先过一下排期，特别关注下周三前确认接口超时配置"
        let match = KeywordMatcher.findFirstMatch(
            in: text,
            keywords: ["需要关注", "特别关注"]
        )

        #expect(match != nil)
        #expect(match?.keyword == "特别关注")
        #expect(match.map { String(text[$0.range]) } == "特别关注")
    }

    @Test("Prefers longest keyword when multiple match at same start position")
    func prefersLongestAtSamePosition() {
        let text = "这里特别关注一下性能指标"
        let match = KeywordMatcher.findFirstMatch(
            in: text,
            keywords: ["特别", "特别关注"]
        )

        #expect(match?.keyword == "特别关注")
    }

    @Test("Matches English keywords case-insensitively")
    func matchesCaseInsensitive() {
        let text = "Please remember action item update the migration script"
        let match = KeywordMatcher.findFirstMatch(
            in: text,
            keywords: ["Action Item"]
        )

        #expect(match?.keyword == "Action Item")
        #expect(match.map { String(text[$0.range]).lowercased() } == "action item")
    }

    @Test("Skips matches before searchStart")
    func respectsSearchStart() throws {
        let text = "特别关注第一件事。然后需要关注第二件事"
        let first = try #require(KeywordMatcher.findFirstMatch(in: text, keywords: ["特别关注", "需要关注"]))
        let second = KeywordMatcher.findFirstMatch(
            in: text,
            keywords: ["特别关注", "需要关注"],
            from: first.range.upperBound
        )

        #expect(second?.keyword == "需要关注")
    }

    @Test("Cleans leading punctuation and surrounding whitespace")
    func cleansCapturedContent() {
        #expect(KeywordMatcher.cleanCapturedContent("  ，： 下周三前确认接口  ") == "下周三前确认接口")
        #expect(KeywordMatcher.cleanCapturedContent("：，。  ") == "")
        #expect(KeywordMatcher.cleanCapturedContent("- 记得更新上线单。") == "记得更新上线单。")
    }

    @Test("Parses and deduplicates keyword lists with mixed separators")
    func parsesKeywordList() {
        let parsed = AppConfiguration.parseKeywordList(from: "特别关注，需要关注, 特别关注\n重点关注； 记一下")
        #expect(parsed == ["特别关注", "需要关注", "重点关注", "记一下"])
    }

    @Test("Detects partial trigger keyword prefixes only at the tail for speculative pre-warm")
    func endsWithTriggerPrefixDetectsPartialKeywordsOnlyAtTail() {
        let keywords = ["特别关注", "重点关注", "需要关注", "记一下"]

        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "特", keywords: keywords) == true)
        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "我们来看特别", keywords: keywords) == true)
        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "好，记一", keywords: keywords) == true)
        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "需，", keywords: keywords) == true)

        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "", keywords: keywords) == false)
        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "大家好今天开会", keywords: keywords) == false)
        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "特别关注", keywords: keywords) == false)
        #expect(KeywordMatcher.endsWithTriggerPrefix(in: "已经记完了", keywords: keywords) == false)
    }
}
