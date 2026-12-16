import Foundation

/// Accumulates `SpeechTranscriber` volatile + finalized segments into a continuous transcript stream
/// with safe session-ID boundaries for `VoiceTodoStateMachine`.
public struct StreamingTranscriptAccumulator: Sendable {
    public private(set) var sessionID: Int
    public private(set) var finalizedPrefix: String = ""
    public private(set) var currentVolatile: String = ""
    public private(set) var pendingReset: Bool = false

    private let maxIdlePrefixLength: Int

    public init(initialSessionID: Int = 1, maxIdlePrefixLength: Int = 400) {
        self.sessionID = initialSessionID
        self.maxIdlePrefixLength = max(1, maxIdlePrefixLength)
    }

    public mutating func receive(segmentText: String, isFinal: Bool) -> (transcript: String, sessionID: Int) {
        if isFinal {
            finalizedPrefix += segmentText
            currentVolatile = ""
        } else {
            currentVolatile = segmentText
        }
        return (finalizedPrefix + currentVolatile, sessionID)
    }

    public mutating func markShouldResetSession() {
        if currentVolatile.isEmpty {
            finalizedPrefix = ""
            pendingReset = false
            sessionID += 1
        } else {
            pendingReset = true
        }
    }

    public mutating func completePendingResetIfIdle(isIdle: Bool) {
        guard isIdle, currentVolatile.isEmpty else { return }
        if pendingReset || finalizedPrefix.count >= maxIdlePrefixLength {
            finalizedPrefix = ""
            pendingReset = false
            sessionID += 1
        }
    }

    public mutating func resetAll() {
        finalizedPrefix = ""
        currentVolatile = ""
        pendingReset = false
        sessionID += 1
    }
}
