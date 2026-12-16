import Foundation

public struct CapturedTodo: Equatable, Sendable {
    public let keyword: String
    public let content: String
    public let capturedAt: Date

    public init(keyword: String, content: String, capturedAt: Date) {
        self.keyword = keyword
        self.content = content
        self.capturedAt = capturedAt
    }
}

public enum CapturePhase: Equatable, Sendable {
    case idle
    case capturing(keyword: String, liveContent: String)
}

public enum StateMachineEvent: Equatable, Sendable {
    case none
    case startedCapturing(keyword: String)
    case updatedCapture(keyword: String, liveContent: String)
    case committed(CapturedTodo, shouldResetSession: Bool)
    case cancelledEmpty(keyword: String)
}

public struct VoiceTodoStateMachine: Sendable {
    private struct ActiveCapture: Sendable {
        let keyword: String
        let occurrenceIndex: Int
        var liveContent: String
        var lastChangeTime: Date
    }

    public private(set) var phase: CapturePhase = .idle
    public var triggerKeywords: [String]
    public var stopKeywords: [String]
    public var silenceTimeoutSeconds: TimeInterval

    private var activeSessionID: Int?
    private var lastTranscript: String = ""
    private var consumedTriggerCounts: [String: Int] = [:]
    private var activeCapture: ActiveCapture?

    public init(
        triggerKeywords: [String],
        stopKeywords: [String],
        silenceTimeoutSeconds: TimeInterval = 2.5
    ) {
        self.triggerKeywords = triggerKeywords
        self.stopKeywords = stopKeywords
        self.silenceTimeoutSeconds = max(0.5, silenceTimeoutSeconds)
    }

    public mutating func processTranscript(
        _ transcript: String,
        sessionID: Int,
        now: Date
    ) -> StateMachineEvent {
        if activeSessionID != sessionID {
            activeSessionID = sessionID
            consumedTriggerCounts = [:]
            lastTranscript = ""
            activeCapture = nil
            phase = .idle
        }

        lastTranscript = transcript

        if activeCapture == nil {
            guard let (match, occurrenceIndex) = findNextUnconsumedTrigger(in: transcript) else {
                return .none
            }

            let rawTail = String(transcript[match.range.upperBound...])
            return beginCapture(
                keyword: match.keyword,
                occurrenceIndex: occurrenceIndex,
                tailStart: match.range.upperBound,
                rawTail: rawTail,
                fullTranscript: transcript,
                now: now
            )
        }

        guard let capture = activeCapture else { return .none }
        let ranges = KeywordMatcher.allRanges(of: capture.keyword, in: transcript)
        guard capture.occurrenceIndex < ranges.count else {
            // ASR temporarily edited the keyword text; preserve existing live content until timeout or recovery.
            return .none
        }

        let matchRange = ranges[capture.occurrenceIndex]
        let rawTail = String(transcript[matchRange.upperBound...])
        return updateCapture(
            capture: capture,
            rawTail: rawTail,
            tailStart: matchRange.upperBound,
            fullTranscript: transcript,
            now: now
        )
    }

    public mutating func tick(now: Date) -> StateMachineEvent {
        guard let capture = activeCapture else { return .none }
        guard now.timeIntervalSince(capture.lastChangeTime) >= silenceTimeoutSeconds else {
            return .none
        }

        return finalizeActiveCapture(
            contentOverride: nil,
            consumedEnd: lastTranscript.endIndex,
            now: now
        )
    }

    public mutating func finishCurrentCapture(now: Date) -> StateMachineEvent {
        guard activeCapture != nil else { return .none }
        return finalizeActiveCapture(
            contentOverride: nil,
            consumedEnd: lastTranscript.endIndex,
            now: now
        )
    }

    public mutating func cancelCurrentCapture() -> StateMachineEvent {
        guard let capture = activeCapture else { return .none }
        recordConsumedTriggers(in: lastTranscript, upTo: lastTranscript.endIndex)
        activeCapture = nil
        phase = .idle
        return .cancelledEmpty(keyword: capture.keyword)
    }

    public mutating func handleSessionEnded(now: Date) -> StateMachineEvent {
        guard activeCapture != nil else { return .none }
        return finalizeActiveCapture(
            contentOverride: nil,
            consumedEnd: lastTranscript.endIndex,
            now: now
        )
    }

    // MARK: - Private Helpers

    private func findNextUnconsumedTrigger(in transcript: String) -> (KeywordMatch, Int)? {
        let validKeywords = triggerKeywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !validKeywords.isEmpty else { return nil }

        var best: (match: KeywordMatch, occurrenceIndex: Int)?

        for keyword in validKeywords {
            let key = keyword.lowercased()
            let skipCount = consumedTriggerCounts[key, default: 0]
            let ranges = KeywordMatcher.allRanges(of: keyword, in: transcript)
            guard skipCount < ranges.count else { continue }

            let candidateRange = ranges[skipCount]
            let candidateMatch = KeywordMatch(keyword: keyword, range: candidateRange)

            if let current = best {
                if candidateRange.lowerBound < current.match.range.lowerBound {
                    best = (candidateMatch, skipCount)
                } else if candidateRange.lowerBound == current.match.range.lowerBound,
                          keyword.count > current.match.keyword.count {
                    best = (candidateMatch, skipCount)
                }
            } else {
                best = (candidateMatch, skipCount)
            }
        }

        return best.map { ($0.match, $0.occurrenceIndex) }
    }

    private mutating func beginCapture(
        keyword: String,
        occurrenceIndex: Int,
        tailStart: String.Index,
        rawTail: String,
        fullTranscript: String,
        now: Date
    ) -> StateMachineEvent {
        let initialCapture = ActiveCapture(
            keyword: keyword,
            occurrenceIndex: occurrenceIndex,
            liveContent: "",
            lastChangeTime: now
        )
        let advanced = advanceLeadingTriggers(
            from: initialCapture,
            tailStart: tailStart,
            fullTranscript: fullTranscript,
            now: now
        )
        let effectiveCapture = advanced.capture
        let effectiveTail = String(fullTranscript[advanced.tailStart...])
        activeCapture = effectiveCapture

        if let stopMatch = KeywordMatcher.findFirstMatch(in: effectiveTail, keywords: stopKeywords) {
            let beforeStop = String(effectiveTail[..<stopMatch.range.lowerBound])
            let cleaned = KeywordMatcher.trimTrailingStopConnectors(
                KeywordMatcher.cleanCapturedContent(beforeStop)
            )
            let consumedEnd = computeStopEndIndex(
                in: fullTranscript,
                keyword: effectiveCapture.keyword,
                occurrenceIndex: effectiveCapture.occurrenceIndex,
                stopOffset: effectiveTail.distance(from: effectiveTail.startIndex, to: stopMatch.range.upperBound)
            )
            return finalizeActiveCapture(contentOverride: cleaned, consumedEnd: consumedEnd, now: now)
        }

        let cleaned = KeywordMatcher.cleanCapturedContent(effectiveTail)
        activeCapture?.liveContent = cleaned
        phase = .capturing(keyword: effectiveCapture.keyword, liveContent: cleaned)

        if cleaned.isEmpty {
            return .startedCapturing(keyword: effectiveCapture.keyword)
        } else {
            return .updatedCapture(keyword: effectiveCapture.keyword, liveContent: cleaned)
        }
    }

    private mutating func updateCapture(
        capture: ActiveCapture,
        rawTail: String,
        tailStart: String.Index,
        fullTranscript: String,
        now: Date
    ) -> StateMachineEvent {
        let advanced = advanceLeadingTriggers(
            from: capture,
            tailStart: tailStart,
            fullTranscript: fullTranscript,
            now: now
        )
        let effectiveCapture = advanced.capture
        let effectiveTailStart = advanced.tailStart
        let effectiveTail = advanced.switched ? String(fullTranscript[effectiveTailStart...]) : rawTail
        if advanced.switched {
            activeCapture = effectiveCapture
        }

        if let stopMatch = KeywordMatcher.findFirstMatch(in: effectiveTail, keywords: stopKeywords) {
            let beforeStop = String(effectiveTail[..<stopMatch.range.lowerBound])
            let cleaned = KeywordMatcher.trimTrailingStopConnectors(
                KeywordMatcher.cleanCapturedContent(beforeStop)
            )
            let stopDistance = effectiveTail.distance(from: effectiveTail.startIndex, to: stopMatch.range.upperBound)
            let consumedEnd = fullTranscript.index(
                effectiveTailStart,
                offsetBy: stopDistance,
                limitedBy: fullTranscript.endIndex
            ) ?? fullTranscript.endIndex
            return finalizeActiveCapture(contentOverride: cleaned, consumedEnd: consumedEnd, now: now)
        }

        let cleaned = KeywordMatcher.cleanCapturedContent(effectiveTail)
        if advanced.switched {
            activeCapture?.liveContent = cleaned
            activeCapture?.lastChangeTime = now
            phase = .capturing(keyword: effectiveCapture.keyword, liveContent: cleaned)
            if cleaned.isEmpty {
                return .startedCapturing(keyword: effectiveCapture.keyword)
            } else {
                return .updatedCapture(keyword: effectiveCapture.keyword, liveContent: cleaned)
            }
        }

        guard cleaned != capture.liveContent else {
            return .none
        }

        activeCapture?.liveContent = cleaned
        activeCapture?.lastChangeTime = now
        phase = .capturing(keyword: capture.keyword, liveContent: cleaned)
        return .updatedCapture(keyword: capture.keyword, liveContent: cleaned)
    }

    private mutating func advanceLeadingTriggers(
        from capture: ActiveCapture,
        tailStart: String.Index,
        fullTranscript: String,
        now: Date
    ) -> (capture: ActiveCapture, tailStart: String.Index, switched: Bool) {
        var currentCapture = capture
        var currentTailStart = tailStart
        var switched = false

        while let leadingMatch = KeywordMatcher.findLeadingMatch(
            in: fullTranscript,
            keywords: triggerKeywords,
            from: currentTailStart
        ) {
            let allRanges = KeywordMatcher.allRanges(of: leadingMatch.keyword, in: fullTranscript)
            guard let occIndex = allRanges.firstIndex(where: { $0.lowerBound == leadingMatch.range.lowerBound }) else {
                break
            }
            recordConsumedTriggers(in: fullTranscript, upTo: leadingMatch.range.lowerBound)
            currentCapture = ActiveCapture(
                keyword: leadingMatch.keyword,
                occurrenceIndex: occIndex,
                liveContent: "",
                lastChangeTime: now
            )
            currentTailStart = leadingMatch.range.upperBound
            switched = true
        }

        return (currentCapture, currentTailStart, switched)
    }

    private mutating func finalizeActiveCapture(
        contentOverride: String?,
        consumedEnd: String.Index,
        now: Date
    ) -> StateMachineEvent {
        guard let capture = activeCapture else { return .none }
        let finalContent = (contentOverride ?? capture.liveContent)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        recordConsumedTriggers(in: lastTranscript, upTo: consumedEnd)
        activeCapture = nil
        phase = .idle

        guard !finalContent.isEmpty else {
            return .cancelledEmpty(keyword: capture.keyword)
        }

        let todo = CapturedTodo(keyword: capture.keyword, content: finalContent, capturedAt: now)
        return .committed(todo, shouldResetSession: true)
    }

    private mutating func recordConsumedTriggers(in transcript: String, upTo endIndex: String.Index) {
        let prefix = String(transcript[..<endIndex])
        for keyword in triggerKeywords {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let count = KeywordMatcher.allRanges(of: trimmed, in: prefix).count
            let key = trimmed.lowercased()
            consumedTriggerCounts[key] = max(consumedTriggerCounts[key, default: 0], count)
        }
    }

    private func computeStopEndIndex(
        in fullTranscript: String,
        keyword: String,
        occurrenceIndex: Int,
        stopOffset: Int
    ) -> String.Index {
        let ranges = KeywordMatcher.allRanges(of: keyword, in: fullTranscript)
        guard occurrenceIndex < ranges.count else { return fullTranscript.endIndex }
        let tailStart = ranges[occurrenceIndex].upperBound
        return fullTranscript.index(tailStart, offsetBy: stopOffset, limitedBy: fullTranscript.endIndex)
            ?? fullTranscript.endIndex
    }
}
