import AVFoundation
import Foundation
import Testing
@testable import MeetingFocusTodoCore
@testable import SpeakerVerificationSherpa

@Suite("Voiceprint & AudioRingBuffer Tests")
struct VoiceprintTests {
    @Test("Builds normalized centroid and distinguishes matching vs non-matching embeddings")
    func centroidVerification() throws {
        let owner1: [Float] = [1.0, 0.2, 0.1, 0.0]
        let owner2: [Float] = [0.95, 0.25, 0.08, 0.02]
        let owner3: [Float] = [1.05, 0.18, 0.12, -0.01]

        let profile = try #require(
            SpeakerSimilarity.buildProfile(
                from: [owner1, owner2, owner3],
                modelName: "3dspeaker_campplus"
            )
        )
        #expect(profile.sampleCount == 3)

        let samePerson = SpeakerSimilarity.verify(
            embedding: [0.98, 0.22, 0.09, 0.0],
            against: profile,
            threshold: 0.5
        )
        #expect(samePerson.matched == true)
        #expect(samePerson.score > 0.99)

        let otherPerson = SpeakerSimilarity.verify(
            embedding: [-0.2, 0.95, -0.1, 0.3],
            against: profile,
            threshold: 0.5
        )
        #expect(otherPerson.matched == false)
        #expect(otherPerson.score < 0.2)
    }

    @Test("VoiceprintStore persists, loads, and deletes profiles")
    func voiceprintStoreLifecycle() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceprintStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = VoiceprintStore(fileURL: tmp.appendingPathComponent("voiceprint.json"))
        #expect(store.load() == nil)

        let profile = try #require(
            SpeakerSimilarity.buildProfile(from: [[1, 0, 0], [0.9, 0.1, 0]], modelName: "test")
        )
        try store.save(profile)
        #expect(store.load() == profile)

        try store.delete()
        #expect(store.load() == nil)
    }

    @Test("AudioRingBuffer wraps around cleanly and returns exact most recent window")
    func audioRingBufferWrapAround() {
        let ring = AudioRingBuffer(sampleRate: 10, maxDurationSeconds: 1.0) // capacity = 10
        ring.append([1, 2, 3, 4, 5, 6])
        #expect(ring.recentSamples(seconds: 0.4) == [3, 4, 5, 6])

        ring.append([7, 8, 9, 10, 11, 12])
        #expect(ring.recentSamples(seconds: 1.0) == [3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        #expect(ring.recentSamples(seconds: 0.5) == [8, 9, 10, 11, 12])

        ring.clear()
        #expect(ring.recentSamples(seconds: 1.0).isEmpty)
    }

    @Test("AudioRingBuffer pointer append matches array append without extra copies")
    func audioRingBufferPointerAppend() {
        let ring = AudioRingBuffer(sampleRate: 10, maxDurationSeconds: 1.0)
        let int16Input: [Int16] = [16384, -16384, 8192, -8192]
        int16Input.withUnsafeBufferPointer { buf in
            ring.append(int16Pointer: buf.baseAddress!, count: buf.count)
        }
        let recent = ring.recentSamples(seconds: 0.4)
        #expect(recent.count == 4)
        #expect(abs(recent[0] - 0.5) < 0.001)
        #expect(abs(recent[1] - (-0.5)) < 0.001)

        let floatInput: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
        floatInput.withUnsafeBufferPointer { buf in
            ring.append(floatPointer: buf.baseAddress!, count: buf.count)
        }
        let wrapped = ring.recentSamples(seconds: 1.0)
        #expect(wrapped.count == 10)
        #expect(abs(wrapped.last! - 0.8) < 0.001)
    }

    @Test("AudioRingBuffer extracts historical slice excluding trailing silence")
    func audioRingBufferHistoricalSliceTrimsTrailingSilence() {
        let ring = AudioRingBuffer(sampleRate: 10, maxDurationSeconds: 1.0) // 10 samples
        // 1..12 wrapped -> buffer holds [3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        ring.append([1, 2, 3, 4, 5, 6])
        ring.append([7, 8, 9, 10, 11, 12])

        // Trailing 0.3s (3 samples: 10, 11, 12) are silence; extract 0.4s ending 0.3s ago -> [6, 7, 8, 9]
        let trimmed = ring.recentSamples(durationSeconds: 0.4, endingSecondsAgo: 0.3)
        #expect(trimmed == [6, 7, 8, 9])

        // Requesting more than available before endingSecondsAgo clamps cleanly -> [3, 4, 5, 6, 7, 8, 9]
        let clamped = ring.recentSamples(durationSeconds: 1.0, endingSecondsAgo: 0.3)
        #expect(clamped == [3, 4, 5, 6, 7, 8, 9])
    }

    @Test("SpeechActivityFilter strips silent pauses while retaining voiced segments")
    func speechActivityFilterStripsSilence() {
        let sr = 1000
        let silence = Array(repeating: Float(0.001), count: 1000)
        let voiced = Array(repeating: Float(0.2), count: 500)
        let combined = silence + voiced + silence

        let extracted = SpeechActivityFilter.extractVoicedSamples(
            from: combined,
            sampleRate: sr,
            frameDurationMs: 20,
            rmsThreshold: 0.05,
            hangoverFrames: 2
        )

        #expect(extracted.count >= 500)
        #expect(extracted.count <= 620)
    }

    @Test("SpeechActivityFilter adaptive peak ratio removes elevated ambient noise during pauses")
    func speechActivityFilterAdaptiveNoiseFloor() {
        let sr = 1000
        // Elevated room hum (0.012 RMS) during 2s trailing silence + clear 1s speech (0.12 RMS)
        let speech = Array(repeating: Float(0.12), count: 1000)
        let roomHum = Array(repeating: Float(0.012), count: 2000)
        let combined = speech + roomHum

        let extracted = SpeechActivityFilter.extractVoicedSamples(
            from: combined,
            sampleRate: sr,
            frameDurationMs: 20,
            rmsThreshold: 0.006,
            hangoverFrames: 2,
            relativePeakRatio: 0.20
        )

        // Adaptive threshold = max(0.006, 0.12 * 0.20 = 0.024) strips 0.012 room hum completely!
        #expect(extracted.count >= 1000)
        #expect(extracted.count <= 1100)
    }

    @Test("SpeechActivityFilter noiseFloorMultiplier strips ambient room hum while preserving continuous and soft speech")
    func speechActivityFilterNoiseFloorRemovesRoomHumWithoutChoppingContinuousSpeech() {
        let sr = 1000
        // 1) 1.4s ambient room hum (0.008 RMS) + 0.6s speech (0.08 RMS)
        let hum = Array(repeating: Float(0.008), count: 1400)
        let speech = Array(repeating: Float(0.08), count: 600)
        let humAndSpeech = SpeechActivityFilter.extractVoicedAudio(
            from: hum + speech,
            sampleRate: sr,
            frameDurationMs: 20,
            rmsThreshold: 0.005,
            hangoverFrames: 2,
            noiseFloorMultiplier: 1.9
        )
        #expect(humAndSpeech.samples.count >= 600)
        #expect(humAndSpeech.samples.count <= 760)
        #expect(humAndSpeech.effectiveThreshold > 0.010)

        // 2) Continuous 2.0s speech (0.04..0.09 RMS, no silence floor) -> must NOT clip any speech!
        let continuous = Array(repeating: Float(0.045), count: 1000) + Array(repeating: Float(0.085), count: 1000)
        let keptContinuous = SpeechActivityFilter.extractVoicedAudio(
            from: continuous,
            sampleRate: sr,
            frameDurationMs: 20,
            rmsThreshold: 0.005,
            hangoverFrames: 2,
            noiseFloorMultiplier: 1.9
        )
        #expect(keptContinuous.samples.count == 2000)
        #expect(abs(keptContinuous.effectiveThreshold - 0.005) < 0.0001)

        // 3) Quiet room (0.0015 RMS) + soft speech (0.015 RMS) -> preserves soft speech completely
        let quiet = Array(repeating: Float(0.0015), count: 1200)
        let soft = Array(repeating: Float(0.015), count: 800)
        let keptSoft = SpeechActivityFilter.extractVoicedAudio(
            from: quiet + soft,
            sampleRate: sr,
            frameDurationMs: 20,
            rmsThreshold: 0.005,
            hangoverFrames: 2,
            noiseFloorMultiplier: 1.9
        )
        #expect(keptSoft.samples.count >= 800)
        #expect(keptSoft.samples.count <= 960)
    }

    @Test("SpeechActivityFilter splits enrollment audio into overlapping clips")
    func splitsEnrollmentSegments() {
        let samples = Array(repeating: Float(0.1), count: 16_000 * 6) // 6 seconds
        let clips = SpeechActivityFilter.splitForEnrollment(
            voicedSamples: samples,
            sampleRate: 16_000,
            segmentSeconds: 2.5,
            maxSegments: 3
        )
        #expect(clips.count == 3)
        #expect(clips.allSatisfy { $0.count == 40_000 })
    }

    @Test("Real FP32 sherpa-onnx 3D-Speaker CAM++ model separates same speaker (including short trigger) from another speaker")
    func realSherpa3DSpeakerVerification() throws {
        guard let libDir = try? SherpaSpeakerExtractor.locateLibraryDirectory(),
              let modelURL = try? SherpaSpeakerExtractor.locateModelURL() else {
            return // Skip cleanly when optional sherpa-onnx binaries/model have not been fetched
        }

        let extractor = try SherpaSpeakerExtractor(libraryDirectory: libDir, modelURL: modelURL, numThreads: 2)
        #expect(extractor.embeddingDimension == 192)

        let enrollSamples = try synthesize16kMono(
            voice: "Tingting",
            text: "特别关注，今天下午需要核对接口配置和发布清单，确认完成后通知测试同学。"
        )
        let sameSpeakerSamples = try synthesize16kMono(
            voice: "Tingting",
            text: "需要关注，明天上线之前把灰度开关和回滚预案再检查一遍。"
        )
        let shortTriggerSamples = try synthesize16kMono(
            voice: "Tingting",
            text: "记一下"
        )
        let differentSpeakerSamples = try synthesize16kMono(
            voice: "Eddy (中文（中国大陆）)",
            text: "特别关注，明天上线之前把灰度开关和回滚预案再检查一遍。"
        )

        let enrollClips = SpeechActivityFilter.splitForEnrollment(
            voicedSamples: SpeechActivityFilter.extractVoicedSamples(from: enrollSamples, rmsThreshold: 0.005, hangoverFrames: 4)
        )
        let enrollEmbeddings = try enrollClips.map { try extractor.extractEmbedding(from: $0, sampleRate: 16_000) }
        let profile = try #require(
            SpeakerSimilarity.buildProfile(from: enrollEmbeddings, modelName: extractor.modelName)
        )

        let startTime = Date()
        let sameEmb = try extractor.extractEmbedding(
            from: SpeechActivityFilter.extractVoicedSamples(from: sameSpeakerSamples, rmsThreshold: 0.005, hangoverFrames: 4),
            sampleRate: 16_000
        )
        let elapsedMs = Date().timeIntervalSince(startTime) * 1000
        let shortEmb = try extractor.extractEmbedding(
            from: SpeechActivityFilter.extractVoicedSamples(from: shortTriggerSamples, rmsThreshold: 0.005, hangoverFrames: 4),
            sampleRate: 16_000
        )
        let otherEmb = try extractor.extractEmbedding(
            from: SpeechActivityFilter.extractVoicedSamples(from: differentSpeakerSamples, rmsThreshold: 0.005, hangoverFrames: 4),
            sampleRate: 16_000
        )

        let sameResult = SpeakerSimilarity.verify(embedding: sameEmb, against: profile, threshold: 0.48)
        let shortResult = SpeakerSimilarity.verify(embedding: shortEmb, against: profile, threshold: 0.34)
        let otherResult = SpeakerSimilarity.verify(embedding: otherEmb, against: profile, threshold: 0.48)

        print("FP32 sherpa-onnx 3D-Speaker CAM++ live test -> same=\(sameResult.score), shortTrigger=\(shortResult.score), other=\(otherResult.score), latency=\(String(format: "%.1f", elapsedMs))ms, dim=\(extractor.embeddingDimension)")

        #expect(sameResult.matched == true)
        #expect(shortResult.matched == true)
        #expect(otherResult.matched == false)
        #expect(sameResult.score - otherResult.score > 0.40)
    }

    @Test("PCMFloatFileCodec and SpeakerHelperProtocol round-trip accurately")
    func speakerHelperProtocolRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-\(UUID().uuidString).f32")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let samples: [Float] = [-0.75, -0.25, 0.0, 0.33, 0.99]
        try PCMFloatFileCodec.write(samples, to: tmp)
        let loaded = try PCMFloatFileCodec.read(from: tmp)
        #expect(loaded == samples)

        let profile = try #require(
            SpeakerSimilarity.buildProfile(from: [[1, 0, 0]], modelName: "test")
        )
        let req = SpeakerHelperRequest.verify(
            audioPath: tmp.path,
            sampleRate: 16_000,
            profile: profile,
            threshold: 0.48
        )
        let encoded = try JSONEncoder().encode(req)
        let decoded = try JSONDecoder().decode(SpeakerHelperRequest.self, from: encoded)
        #expect(decoded == req)
    }

    @Test("SpeakerVerificationPolicy evaluates 0.40s+ triggers immediately while deferring early reject under 0.95s")
    func speakerVerificationPolicyThresholds() {
        // Normal 0.50-0.86s triggers ("记一下", "特别关注", "需要关注") evaluate immediately so UI responds right away
        #expect(SpeakerVerificationPolicy.shouldEvaluateTriggerPreGate(voicedDurationSeconds: 0.30) == false)
        #expect(SpeakerVerificationPolicy.shouldEvaluateTriggerPreGate(voicedDurationSeconds: 0.55) == true)
        #expect(SpeakerVerificationPolicy.shouldEvaluateTriggerPreGate(voicedDurationSeconds: 0.86) == true)

        // Early reject is only allowed once >= 0.95s of voiced speech is available
        #expect(SpeakerVerificationPolicy.shouldAllowEarlyPreGateReject(voicedDurationSeconds: 0.55) == false)
        #expect(SpeakerVerificationPolicy.shouldAllowEarlyPreGateReject(voicedDurationSeconds: 0.95) == true)

        // Pre-gate threshold lets 1st-try owner triggers ("记一下" 0.205+) open immediately while keeping non-owners (<=0.187) hidden
        let preGate50 = SpeakerVerificationPolicy.triggerPreGateThreshold(baseThreshold: 0.50)
        #expect(abs(preGate50 - 0.31) < 0.001)
        let preGate38 = SpeakerVerificationPolicy.triggerPreGateThreshold(baseThreshold: 0.38)
        #expect(abs(preGate38 - 0.19) < 0.001)
        #expect(Float(0.205) >= preGate38)
        #expect(Float(0.187) < preGate38)

        // Commit threshold gives short-utterance allowance (<2.0s) and continuity grace when trigger confirmed
        let shortCommit = SpeakerVerificationPolicy.commitThreshold(
            baseThreshold: 0.50,
            voicedDurationSeconds: 1.2,
            triggerWasConfirmed: false
        )
        let normalCommit = SpeakerVerificationPolicy.commitThreshold(
            baseThreshold: 0.50,
            voicedDurationSeconds: 3.0,
            triggerWasConfirmed: false
        )
        let confirmedShortCommit = SpeakerVerificationPolicy.commitThreshold(
            baseThreshold: 0.50,
            voicedDurationSeconds: 1.5,
            triggerWasConfirmed: true
        )
        let confirmedNormalCommit = SpeakerVerificationPolicy.commitThreshold(
            baseThreshold: 0.50,
            voicedDurationSeconds: 3.0,
            triggerWasConfirmed: true
        )
        #expect(abs(shortCommit - 0.42) < 0.001)
        #expect(abs(normalCommit - 0.50) < 0.001)
        #expect(abs(confirmedShortCommit - 0.36) < 0.001)
        #expect(abs(confirmedNormalCommit - 0.44) < 0.001)

        // Strict UI gate: NEVER show unconfirmed/non-owner text in the recording box.
        #expect(
            SpeakerVerificationPolicy.evaluateTriggerPreGate(
                score: 0.205,
                voicedDurationSeconds: 0.66,
                baseThreshold: 0.38
            ) == .confirmedOwner
        )
        #expect(
            SpeakerVerificationPolicy.evaluateTriggerPreGate(
                score: 0.157,
                voicedDurationSeconds: 0.74,
                baseThreshold: 0.38
            ) == .deferForMoreSpeech
        )
        #expect(
            SpeakerVerificationPolicy.evaluateTriggerPreGate(
                score: 0.187,
                voicedDurationSeconds: 1.76,
                baseThreshold: 0.38
            ) == .rejectNonOwner
        )
    }

    @Test("Mid-capture speaker guard interrupts clear non-owner interjections while tolerating a single borderline dip")
    func midCaptureGuardStopsNonOwnerInterjectionWithoutKillingBorderlineDip() {
        #expect(
            SpeakerVerificationPolicy.evaluateMidCaptureSegment(
                score: 0.35,
                voicedDurationSeconds: 1.2,
                baseThreshold: 0.38,
                consecutiveLowCount: 0
            ) == .ownerConfirmed
        )
        // Clear non-owner (< 0.14) interrupts immediately on the first check
        #expect(
            SpeakerVerificationPolicy.evaluateMidCaptureSegment(
                score: 0.11,
                voicedDurationSeconds: 1.2,
                baseThreshold: 0.38,
                consecutiveLowCount: 0
            ) == .interruptNonOwner
        )
        // Single borderline dip (0.16) stays uncertain to protect owner mid-sentence
        #expect(
            SpeakerVerificationPolicy.evaluateMidCaptureSegment(
                score: 0.16,
                voicedDurationSeconds: 1.2,
                baseThreshold: 0.38,
                consecutiveLowCount: 0
            ) == .uncertain
        )
        // Second consecutive low check confirms non-owner takeover and interrupts
        #expect(
            SpeakerVerificationPolicy.evaluateMidCaptureSegment(
                score: 0.16,
                voicedDurationSeconds: 1.2,
                baseThreshold: 0.38,
                consecutiveLowCount: 1
            ) == .interruptNonOwner
        )
        // Too little voiced speech (< 0.90s) never interrupts prematurely
        #expect(
            SpeakerVerificationPolicy.evaluateMidCaptureSegment(
                score: 0.05,
                voicedDurationSeconds: 0.55,
                baseThreshold: 0.38,
                consecutiveLowCount: 2
            ) == .uncertain
        )
    }

    @Test("SpeechActivityFilter tail voiced slice isolates trigger speech from preceding speaker")
    func speechActivityFilterTailVoicedSliceIsolatesTriggerFromPrecedingSpeaker() {
        let sr = 1000
        let shortVoiced = Array(repeating: Float(0.1), count: 900) // 0.90s < 1.10s
        #expect(SpeechActivityFilter.trailingVoicedSlice(from: shortVoiced, sampleRate: sr) == nil)

        let precedingOther = Array(repeating: Float(0.1), count: 700)
        let trailingOwner = Array(repeating: Float(0.5), count: 800)
        let mixed = precedingOther + trailingOwner // 1.50s
        let tail = SpeechActivityFilter.trailingVoicedSlice(from: mixed, sampleRate: sr)
        #expect(tail?.count == 800)
        #expect(tail?.allSatisfy { abs($0 - 0.5) < 0.001 } == true)
    }

    private func synthesize16kMono(voice: String, text: String) throws -> [Float] {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        proc.arguments = ["-v", voice, "--data-format=LEF32@16000", "-o", tmp.path, text]
        try proc.run()
        proc.waitUntilExit()

        let file = try AVAudioFile(forReading: tmp)
        let frameCount = AVAudioFrameCount(file.length)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount))
        try file.read(into: buffer)
        let ptr = try #require(buffer.floatChannelData?[0])
        return Array(UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength)))
    }
}
