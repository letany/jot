import Foundation

public struct VoiceprintProfile: Codable, Equatable, Sendable {
    public let centroid: [Float]
    public let sampleCount: Int
    public let enrolledAt: Date
    public let modelName: String

    public init(centroid: [Float], sampleCount: Int, enrolledAt: Date, modelName: String) {
        self.centroid = centroid
        self.sampleCount = sampleCount
        self.enrolledAt = enrolledAt
        self.modelName = modelName
    }
}

public struct SpeakerVerificationResult: Equatable, Sendable {
    public let matched: Bool
    public let score: Float
    public let voicedDurationSeconds: Double

    public init(matched: Bool, score: Float, voicedDurationSeconds: Double = 0) {
        self.matched = matched
        self.score = score
        self.voicedDurationSeconds = voicedDurationSeconds
    }
}

public enum SpeakerSimilarity {
    public static func l2Normalized(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSq: Float = 0
        for value in vector {
            sumSq += value * value
        }
        let norm = sqrt(sumSq)
        guard norm > 1e-12 else { return Array(repeating: 0, count: vector.count) }
        return vector.map { $0 / norm }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 1e-12 else { return 0 }
        return max(-1, min(1, dot / denom))
    }

    public static func buildProfile(
        from embeddings: [[Float]],
        modelName: String,
        enrolledAt: Date = Date()
    ) -> VoiceprintProfile? {
        guard let first = embeddings.first, !first.isEmpty else { return nil }
        let dimension = first.count
        let valid = embeddings.filter { $0.count == dimension }
        guard !valid.isEmpty else { return nil }

        var sum = Array(repeating: Float(0), count: dimension)
        for sample in valid {
            let normalized = l2Normalized(sample)
            for i in 0..<dimension {
                sum[i] += normalized[i]
            }
        }

        let centroid = l2Normalized(sum)
        guard centroid.contains(where: { abs($0) > 1e-6 }) else { return nil }
        return VoiceprintProfile(
            centroid: centroid,
            sampleCount: valid.count,
            enrolledAt: enrolledAt,
            modelName: modelName
        )
    }

    public static func verify(
        embedding: [Float],
        against profile: VoiceprintProfile,
        threshold: Float
    ) -> SpeakerVerificationResult {
        let score = cosineSimilarity(embedding, profile.centroid)
        return SpeakerVerificationResult(matched: score >= threshold, score: score)
    }
}

public enum TriggerPreGateDecision: Equatable, Sendable {
    /// Passed full trigger pre-gate threshold; owner confirmed and safe to display recording UI.
    case confirmedOwner
    /// Short trigger (< 0.95s) below threshold; keep recording UI hidden and wait for more speech.
    case deferForMoreSpeech
    /// Enough speech (>= 0.95s) and still below threshold; reject non-owner silently without showing UI.
    case rejectNonOwner
}

public enum MidCaptureGuardDecision: Equatable, Sendable {
    /// Recent audio during an open capture still matches the owner.
    case ownerConfirmed
    /// Audio is too short or had a single borderline dip; keep watching.
    case uncertain
    /// Another speaker clearly took over during an open capture; stop immediately.
    case interruptNonOwner
}

public enum SpeakerVerificationPolicy {
    /// Minimum voiced speech duration required to run Gate 1 trigger pre-gate inference.
    /// Lowered to 0.40s so normal triggers ("特别关注"/"需要关注" ~0.75-0.86s, "记一下" ~0.6s)
    /// evaluate immediately and pop up the capture box with zero silent stalling.
    public static let minPreGateEvaluationSeconds: Double = 0.40

    /// Minimum voiced duration required before Gate 1 is allowed to actively REJECT & cancel capture.
    /// If a very short clip (< 0.95s) scores low, Gate 1 defers silently (keeping UI hidden)
    /// until follow-up speech arrives.
    public static let minPreGateRejectSeconds: Double = 0.95

    public static func shouldEvaluateTriggerPreGate(voicedDurationSeconds: Double) -> Bool {
        voicedDurationSeconds >= minPreGateEvaluationSeconds
    }

    public static func shouldAllowEarlyPreGateReject(voicedDurationSeconds: Double) -> Bool {
        voicedDurationSeconds >= minPreGateRejectSeconds
    }

    /// Trigger pre-gate threshold for confirming the owner before showing any live capture UI.
    public static func triggerPreGateThreshold(baseThreshold: Float) -> Float {
        max(0.19, baseThreshold - 0.19)
    }

    /// Strict UI pre-gate decision: never display unconfirmed or non-owner text in the recording box.
    public static func evaluateTriggerPreGate(
        score: Float,
        voicedDurationSeconds: Double,
        baseThreshold: Float
    ) -> TriggerPreGateDecision {
        let confirmedThreshold = triggerPreGateThreshold(baseThreshold: baseThreshold)
        if score >= confirmedThreshold {
            return .confirmedOwner
        }
        return voicedDurationSeconds < minPreGateRejectSeconds ? .deferForMoreSpeech : .rejectNonOwner
    }

    /// Evaluates a recent ~1.6s audio slice during an already-open owner capture to catch
    /// another speaker interrupting and prevent their speech from streaming into the live box.
    public static func evaluateMidCaptureSegment(
        score: Float,
        voicedDurationSeconds: Double,
        baseThreshold: Float,
        consecutiveLowCount: Int
    ) -> MidCaptureGuardDecision {
        let confirmedThreshold = triggerPreGateThreshold(baseThreshold: baseThreshold)
        if score >= confirmedThreshold {
            return .ownerConfirmed
        }
        guard voicedDurationSeconds >= 0.90 else {
            return .uncertain
        }
        let immediateRejectFloor = max(0.14, confirmedThreshold - 0.05)
        if score < immediateRejectFloor || (consecutiveLowCount + 1) >= 2 {
            return .interruptNonOwner
        }
        return .uncertain
    }

    /// Final commit threshold applies a short-utterance allowance (< 2.0s) and continuity grace
    /// when Gate 1 strongly confirmed the owner's voice.
    public static func commitThreshold(
        baseThreshold: Float,
        voicedDurationSeconds: Double,
        triggerWasConfirmed: Bool = false
    ) -> Float {
        var threshold = baseThreshold
        if voicedDurationSeconds < 2.0 {
            threshold -= 0.08
            if triggerWasConfirmed {
                threshold -= 0.06
            }
        } else if triggerWasConfirmed {
            threshold -= 0.06
        }
        let floor: Float = (voicedDurationSeconds < 1.6 && triggerWasConfirmed) ? 0.22 : 0.24
        return max(floor, threshold)
    }
}

public struct VoiceprintStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = VoiceprintStore.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("MeetingFocusTodo", isDirectory: true)
            .appendingPathComponent("voiceprint.json")
    }

    public func load() -> VoiceprintProfile? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(VoiceprintProfile.self, from: data)
    }

    public func save(_ profile: VoiceprintProfile) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let data = try encoder.encode(profile)
        try data.write(to: fileURL, options: [.atomic])
    }

    public func delete() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
