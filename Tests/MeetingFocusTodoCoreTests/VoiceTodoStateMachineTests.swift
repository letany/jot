import Foundation
import Testing
@testable import MeetingFocusTodoCore

@Suite("VoiceTodoStateMachine Tests")
struct VoiceTodoStateMachineTests {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeMachine(silenceTimeout: TimeInterval = 2.5) -> VoiceTodoStateMachine {
        VoiceTodoStateMachine(
            triggerKeywords: ["特别关注", "需要关注"],
            stopKeywords: ["记录结束", "好了"],
            silenceTimeoutSeconds: silenceTimeout
        )
    }

    @Test("Ignores normal conversation without trigger keywords")
    func ignoresNormalSpeech() {
        var machine = makeMachine()
        let event = machine.processTranscript("大家好，今天先同步一下本周进度", sessionID: 1, now: baseTime)

        #expect(event == .none)
        #expect(machine.phase == .idle)
    }

    @Test("Triggers capture and commits after silence timeout")
    func capturesAndCommitsOnSilence() {
        var machine = makeMachine(silenceTimeout: 2.5)

        let e1 = machine.processTranscript("接下来特别关注", sessionID: 1, now: baseTime)
        #expect(e1 == .startedCapturing(keyword: "特别关注"))
        #expect(machine.phase == .capturing(keyword: "特别关注", liveContent: ""))

        let e2 = machine.processTranscript(
            "接下来特别关注，明天上线前核对灰度配置",
            sessionID: 1,
            now: baseTime.addingTimeInterval(0.8)
        )
        #expect(e2 == .updatedCapture(keyword: "特别关注", liveContent: "明天上线前核对灰度配置"))

        // Still within silence window at +2.0s after last change
        let e3 = machine.tick(now: baseTime.addingTimeInterval(2.8))
        #expect(e3 == .none)

        // Silence timeout reached at +2.5s after last change (0.8 + 2.5 = 3.3s)
        let commitTime = baseTime.addingTimeInterval(3.3)
        let e4 = machine.tick(now: commitTime)
        #expect(
            e4 == .committed(
                CapturedTodo(keyword: "特别关注", content: "明天上线前核对灰度配置", capturedAt: commitTime),
                shouldResetSession: true
            )
        )
        #expect(machine.phase == .idle)
    }

    @Test("Extends capture when user pauses briefly then continues speaking")
    func extendsCaptureOnContinuedSpeech() {
        var machine = makeMachine(silenceTimeout: 2.5)

        _ = machine.processTranscript("特别关注，先把监控补齐", sessionID: 1, now: baseTime)
        #expect(machine.tick(now: baseTime.addingTimeInterval(1.5)) == .none)

        let e2 = machine.processTranscript(
            "特别关注，先把监控补齐，再同步测试同学",
            sessionID: 1,
            now: baseTime.addingTimeInterval(1.8)
        )
        #expect(e2 == .updatedCapture(keyword: "特别关注", liveContent: "先把监控补齐，再同步测试同学"))

        // Duplicate callback with unchanged content must NOT extend timeout forever
        let dup = machine.processTranscript(
            "特别关注，先把监控补齐，再同步测试同学",
            sessionID: 1,
            now: baseTime.addingTimeInterval(3.8)
        )
        #expect(dup == .none)

        let commitTime = baseTime.addingTimeInterval(4.3)
        let e3 = machine.tick(now: commitTime)
        #expect(
            e3 == .committed(
                CapturedTodo(keyword: "特别关注", content: "先把监控补齐，再同步测试同学", capturedAt: commitTime),
                shouldResetSession: true
            )
        )
    }

    @Test("Handles ASR prefix revisions before trigger keyword without corrupting captured text")
    func handlesASRPrefixRevision() {
        var machine = makeMachine(silenceTimeout: 2.5)

        _ = machine.processTranscript("我们先看一下这个需求，特别关注，接口超时设置", sessionID: 1, now: baseTime)
        // ASR shortens "看一下" -> "看下" before the keyword
        let e2 = machine.processTranscript(
            "我们先看下这个需求，特别关注，接口超时设置要改成十秒",
            sessionID: 1,
            now: baseTime.addingTimeInterval(0.6)
        )

        #expect(e2 == .updatedCapture(keyword: "特别关注", liveContent: "接口超时设置要改成十秒"))
    }

    @Test("Cancels silently when keyword is followed only by silence")
    func cancelsEmptyCaptureOnSilence() {
        var machine = makeMachine(silenceTimeout: 2.5)

        _ = machine.processTranscript("特别关注", sessionID: 1, now: baseTime)
        let e2 = machine.tick(now: baseTime.addingTimeInterval(3.1))

        #expect(e2 == .cancelledEmpty(keyword: "特别关注"))
        #expect(machine.phase == .idle)
    }

    @Test("Commits immediately when stop keyword is spoken and strips stop keyword")
    func commitsOnStopKeyword() {
        var machine = makeMachine(silenceTimeout: 2.5)

        _ = machine.processTranscript("需要关注，周五前把回滚脚本演练一遍", sessionID: 1, now: baseTime)
        let stopTime = baseTime.addingTimeInterval(1.0)
        let e2 = machine.processTranscript(
            "需要关注，周五前把回滚脚本演练一遍，记录结束",
            sessionID: 1,
            now: stopTime
        )

        #expect(
            e2 == .committed(
                CapturedTodo(keyword: "需要关注", content: "周五前把回滚脚本演练一遍", capturedAt: stopTime),
                shouldResetSession: true
            )
        )
        #expect(machine.phase == .idle)
    }

    @Test("Does not split mid-sentence if another trigger phrase appears inside captured text")
    func keepsEmbeddedTriggerPhraseInsideTodo() {
        var machine = makeMachine(silenceTimeout: 2.0)

        let e1 = machine.processTranscript(
            "特别关注，这个接口需要关注超时重试",
            sessionID: 1,
            now: baseTime
        )
        #expect(e1 == .updatedCapture(keyword: "特别关注", liveContent: "这个接口需要关注超时重试"))

        let commitTime = baseTime.addingTimeInterval(2.1)
        let e2 = machine.tick(now: commitTime)
        #expect(
            e2 == .committed(
                CapturedTodo(keyword: "特别关注", content: "这个接口需要关注超时重试", capturedAt: commitTime),
                shouldResetSession: true
            )
        )
    }

    @Test("Does not re-trigger on already committed keyword before session rotates")
    func doesNotRetriggerInSameSession() {
        var machine = makeMachine(silenceTimeout: 2.0)

        _ = machine.processTranscript("特别关注，核对账单，好了", sessionID: 1, now: baseTime)
        #expect(machine.phase == .idle)

        // Same session emits slightly more trailing chatter without a new keyword
        let chatter = machine.processTranscript(
            "特别关注，核对账单，好了，我们继续看下一页",
            sessionID: 1,
            now: baseTime.addingTimeInterval(0.5)
        )
        #expect(chatter == .none)
        #expect(machine.phase == .idle)

        // Second keyword in the SAME session still triggers cleanly
        let second = machine.processTranscript(
            "特别关注，核对账单，好了，我们继续看下一页，需要关注，补充压测报告",
            sessionID: 1,
            now: baseTime.addingTimeInterval(1.0)
        )
        #expect(second == .updatedCapture(keyword: "需要关注", liveContent: "补充压测报告"))
    }

    @Test("Resets cursor cleanly when recognition session ID changes")
    func resetsOnNewSessionID() {
        var machine = makeMachine(silenceTimeout: 2.0)

        _ = machine.processTranscript("特别关注，第一条，好了", sessionID: 1, now: baseTime)
        let secondSession = machine.processTranscript(
            "特别关注，第二条",
            sessionID: 2,
            now: baseTime.addingTimeInterval(1.0)
        )
        #expect(secondSession == .updatedCapture(keyword: "特别关注", liveContent: "第二条"))
    }

    @Test("Commits pending capture when recognition session unexpectedly ends")
    func commitsPendingOnSessionEnded() {
        var machine = makeMachine(silenceTimeout: 2.5)

        _ = machine.processTranscript("需要关注，确认告警群配置", sessionID: 1, now: baseTime)
        let endTime = baseTime.addingTimeInterval(0.7)
        let event = machine.handleSessionEnded(now: endTime)

        #expect(
            event == .committed(
                CapturedTodo(keyword: "需要关注", content: "确认告警群配置", capturedAt: endTime),
                shouldResetSession: true
            )
        )
        #expect(machine.phase == .idle)
    }

    @Test("Supports manual finish and cancel controls")
    func manualFinishAndCancel() {
        var machine = makeMachine(silenceTimeout: 5.0)
        _ = machine.processTranscript("特别关注，马上发群通知", sessionID: 1, now: baseTime)

        let finished = machine.finishCurrentCapture(now: baseTime.addingTimeInterval(0.3))
        #expect(
            finished == .committed(
                CapturedTodo(keyword: "特别关注", content: "马上发群通知", capturedAt: baseTime.addingTimeInterval(0.3)),
                shouldResetSession: true
            )
        )

        _ = machine.processTranscript("需要关注，误触发的内容", sessionID: 2, now: baseTime.addingTimeInterval(1.0))
        let cancelled = machine.cancelCurrentCapture()
        #expect(cancelled == .cancelledEmpty(keyword: "需要关注"))
        #expect(machine.phase == .idle)
    }

    @Test("Allows same trigger keyword again in same session after silence commit")
    func allowsSameTriggerAgainInSameSession() {
        var machine = makeMachine(silenceTimeout: 2.0)

        _ = machine.processTranscript("特别关注，第一条任务", sessionID: 1, now: baseTime)
        let firstCommit = machine.tick(now: baseTime.addingTimeInterval(2.1))
        #expect(
            firstCommit == .committed(
                CapturedTodo(keyword: "特别关注", content: "第一条任务", capturedAt: baseTime.addingTimeInterval(2.1)),
                shouldResetSession: true
            )
        )

        let secondTrigger = machine.processTranscript(
            "特别关注，第一条任务，特别关注，第二条任务",
            sessionID: 1,
            now: baseTime.addingTimeInterval(3.0)
        )
        #expect(secondTrigger == .updatedCapture(keyword: "特别关注", liveContent: "第二条任务"))
    }

    @Test("Cancels without writing empty item when stop keyword immediately follows trigger")
    func cancelsEmptyContentBeforeStopKeyword() {
        var machine = makeMachine(silenceTimeout: 2.0)

        let event = machine.processTranscript("特别关注，好了", sessionID: 1, now: baseTime)
        #expect(event == .cancelledEmpty(keyword: "特别关注"))
        #expect(machine.phase == .idle)

        // Should not re-trigger on trailing chatter
        let after = machine.processTranscript("特别关注，好了，没事了", sessionID: 1, now: baseTime.addingTimeInterval(0.5))
        #expect(after == .none)
    }

    @Test("Switches trigger cleanly without leaking trigger words when keywords are spoken back-to-back")
    func switchesTriggerCleanlyWithoutLeakingTriggerWords() {
        var machine = VoiceTodoStateMachine(
            triggerKeywords: ["特别关注", "需要关注", "记一下"],
            stopKeywords: ["好了"],
            silenceTimeoutSeconds: 2.5
        )

        // Progressive stream: "记一下" -> "记一下，特" -> "记一下，特别关注" -> "记一下，特别关注，明天核对发布清单"
        #expect(machine.processTranscript("记一下", sessionID: 1, now: baseTime) == .startedCapturing(keyword: "记一下"))
        #expect(machine.processTranscript("记一下，特", sessionID: 1, now: baseTime.addingTimeInterval(0.4)) == .updatedCapture(keyword: "记一下", liveContent: "特"))
        #expect(machine.processTranscript("记一下，特别关注", sessionID: 1, now: baseTime.addingTimeInterval(0.8)) == .startedCapturing(keyword: "特别关注"))
        #expect(machine.phase == .capturing(keyword: "特别关注", liveContent: ""))

        let updated = machine.processTranscript(
            "记一下，特别关注，明天核对发布清单",
            sessionID: 1,
            now: baseTime.addingTimeInterval(1.4)
        )
        #expect(updated == .updatedCapture(keyword: "特别关注", liveContent: "明天核对发布清单"))

        let committed = machine.tick(now: baseTime.addingTimeInterval(4.0))
        #expect(
            committed == .committed(
                CapturedTodo(keyword: "特别关注", content: "明天核对发布清单", capturedAt: baseTime.addingTimeInterval(4.0)),
                shouldResetSession: true
            )
        )
    }

    @Test("Cancels empty instead of saving trigger keywords when only multiple trigger words are spoken")
    func cancelsEmptyWhenOnlyMultipleTriggerWordsSpoken() {
        var machine = VoiceTodoStateMachine(
            triggerKeywords: ["特别关注", "需要关注", "记一下"],
            stopKeywords: ["好了"],
            silenceTimeoutSeconds: 2.0
        )

        #expect(machine.processTranscript("特别关注，需要关注，记一下", sessionID: 1, now: baseTime) == .startedCapturing(keyword: "记一下"))
        #expect(machine.phase == .capturing(keyword: "记一下", liveContent: ""))

        let cancelled = machine.tick(now: baseTime.addingTimeInterval(2.2))
        #expect(cancelled == .cancelledEmpty(keyword: "记一下"))
        #expect(machine.phase == .idle)

        // Previously skipped triggers must stay consumed and never re-trigger in the same session
        #expect(machine.processTranscript("特别关注，需要关注，记一下，嗯", sessionID: 1, now: baseTime.addingTimeInterval(2.5)) == .none)
    }
}
