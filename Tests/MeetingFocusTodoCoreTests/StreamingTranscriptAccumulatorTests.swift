import Foundation
import Testing
@testable import MeetingFocusTodoCore

@Suite("StreamingTranscriptAccumulator Integration Tests")
struct StreamingTranscriptAccumulatorTests {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeMachine() -> VoiceTodoStateMachine {
        VoiceTodoStateMachine(
            triggerKeywords: ["特别关注", "需要关注"],
            stopKeywords: ["记录结束", "好了"],
            silenceTimeoutSeconds: 2.5
        )
    }

    @Test("Stitches multi-segment capture across isFinal boundary without dropping continuation")
    func stitchesAcrossFinalBoundary() {
        var accumulator = StreamingTranscriptAccumulator()
        var machine = makeMachine()

        let u1 = accumulator.receive(segmentText: "大家好，今天先同步进度。", isFinal: true)
        _ = machine.processTranscript(u1.transcript, sessionID: u1.sessionID, now: baseTime)
        accumulator.completePendingResetIfIdle(isIdle: machine.phase == .idle)

        let u2 = accumulator.receive(segmentText: "特别关注，先把监控补齐。", isFinal: true)
        let e2 = machine.processTranscript(u2.transcript, sessionID: u2.sessionID, now: baseTime.addingTimeInterval(1.0))
        #expect(e2 == .updatedCapture(keyword: "特别关注", liveContent: "先把监控补齐。"))
        accumulator.completePendingResetIfIdle(isIdle: machine.phase == .idle)

        let u3 = accumulator.receive(segmentText: "再同步给测试同学", isFinal: false)
        let e3 = machine.processTranscript(u3.transcript, sessionID: u3.sessionID, now: baseTime.addingTimeInterval(2.0))
        #expect(e3 == .updatedCapture(keyword: "特别关注", liveContent: "先把监控补齐。再同步给测试同学"))

        let commit = machine.tick(now: baseTime.addingTimeInterval(4.6))
        #expect(
            commit == .committed(
                CapturedTodo(keyword: "特别关注", content: "先把监控补齐。再同步给测试同学", capturedAt: baseTime.addingTimeInterval(4.6)),
                shouldResetSession: true
            )
        )
    }

    @Test("Defers reset until volatile segment finalizes so late isFinal never re-triggers")
    func defersResetWhenVolatileNonEmpty() {
        var accumulator = StreamingTranscriptAccumulator()
        var machine = makeMachine()

        let u1 = accumulator.receive(segmentText: "特别关注，核对账单，好了", isFinal: false)
        let e1 = machine.processTranscript(u1.transcript, sessionID: u1.sessionID, now: baseTime)
        #expect(
            e1 == .committed(
                CapturedTodo(keyword: "特别关注", content: "核对账单", capturedAt: baseTime),
                shouldResetSession: true
            )
        )
        accumulator.markShouldResetSession()
        #expect(accumulator.sessionID == 1)
        #expect(accumulator.pendingReset == true)

        // Final version of the same segment arrives slightly later — must NOT re-trigger
        let u2 = accumulator.receive(segmentText: "特别关注，核对账单，好了。", isFinal: true)
        let e2 = machine.processTranscript(u2.transcript, sessionID: u2.sessionID, now: baseTime.addingTimeInterval(0.3))
        #expect(e2 == .none)
        accumulator.completePendingResetIfIdle(isIdle: machine.phase == .idle)

        // Now session has cleanly reset for future utterances
        #expect(accumulator.sessionID == 2)
        #expect(accumulator.finalizedPrefix == "")

        let u3 = accumulator.receive(segmentText: "特别关注，准备压测报告", isFinal: false)
        let e3 = machine.processTranscript(u3.transcript, sessionID: u3.sessionID, now: baseTime.addingTimeInterval(1.0))
        #expect(e3 == .updatedCapture(keyword: "特别关注", liveContent: "准备压测报告"))
    }

    @Test("Bounds idle finalizedPrefix length to avoid unbounded memory growth during long meetings")
    func boundsIdleMemoryGrowth() {
        var accumulator = StreamingTranscriptAccumulator(initialSessionID: 1, maxIdlePrefixLength: 20)

        _ = accumulator.receive(segmentText: "这是一段非常长的普通会议闲聊内容超过二十个字", isFinal: true)
        accumulator.completePendingResetIfIdle(isIdle: true)

        #expect(accumulator.finalizedPrefix == "")
        #expect(accumulator.sessionID == 2)
    }
}
