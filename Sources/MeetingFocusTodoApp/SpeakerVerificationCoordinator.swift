import Foundation
import MeetingFocusTodoCore
import OSLog

/// Manages an ephemeral out-of-process `JotSpeakerHelper` worker running original FP32 3D-Speaker CAM++
/// (via sherpa-onnx) so speaker verification never inflates the main Jot app's memory. The helper spawns
/// on demand when a trigger keyword hits (or during enrollment) and exits cleanly after 8s of inactivity (back to 0 MB).
final class SpeakerVerificationCoordinator: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.local.MeetingFocusTodo", category: "SpeakerVerifier")
    private let queue = DispatchQueue(label: "com.local.MeetingFocusTodo.speaker-verifier", qos: .userInitiated)
    private let idleTimeoutSeconds: Double = 15.0

    private var helperProcess: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?

    deinit {
        terminateHelperLocked()
    }

    func shutdown() {
        queue.async {
            self.terminateHelperLocked()
        }
    }

    /// Spawns the ephemeral helper asynchronously in the background if it is currently idle/exited,
    /// hiding cold-start ONNX load (~200ms) behind the remaining syllables of a spoken trigger keyword.
    func prewarmIfNeeded() {
        queue.async {
            if let proc = self.helperProcess, proc.isRunning {
                return
            }
            do {
                try self.ensureHelperRunningLocked()
            } catch {
                Self.logger.error("Speculative helper prewarm failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func enroll(samples: [Float], sampleRate: Int = 16_000) async throws -> VoiceprintProfile {
        let response = try await runRequest(samples: samples) { audioPath in
            .enroll(audioPath: audioPath, sampleRate: sampleRate)
        }
        guard response.ok, let profile = response.profile else {
            throw NSError(
                domain: "JotSpeakerHelper",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: response.error ?? "声纹提取失败"]
            )
        }
        return profile
    }

    /// Returns nil when voiced speech in the window is too short to evaluate (< 0.40s pre-gate, < 0.35s commit).
    func verify(
        samples: [Float],
        against profile: VoiceprintProfile,
        threshold: Float,
        isTriggerPreGate: Bool = false,
        triggerWasConfirmed: Bool = false,
        sampleRate: Int = 16_000
    ) async throws -> SpeakerVerificationResult? {
        // Single-pass noise-floor-adaptive VAD: removes elevated ambient room hum without clipping continuous or soft speech
        let extraction = SpeechActivityFilter.extractVoicedAudio(
            from: samples,
            sampleRate: sampleRate,
            rmsThreshold: 0.005,
            hangoverFrames: 4,
            noiseFloorMultiplier: 1.9
        )
        let voiced = extraction.samples
        let rawSeconds = Double(samples.count) / Double(sampleRate)
        let voicedSeconds = Double(voiced.count) / Double(sampleRate)
        if isTriggerPreGate {
            guard SpeakerVerificationPolicy.shouldEvaluateTriggerPreGate(voicedDurationSeconds: voicedSeconds) else {
                Self.logger.info("Pre-gate deferred: voiced=\(String(format: "%.2f", voicedSeconds), privacy: .public)s / raw=\(String(format: "%.2f", rawSeconds), privacy: .public)s (p15=\(String(format: "%.4f", extraction.noiseFloorRMS), privacy: .public) p90=\(String(format: "%.4f", extraction.peakSpeechRMS), privacy: .public) vadThr=\(String(format: "%.4f", extraction.effectiveThreshold), privacy: .public))")
                return nil
            }
        } else {
            guard voicedSeconds >= 0.35 else {
                Self.logger.info("Commit verify insufficient audio: voiced=\(String(format: "%.2f", voicedSeconds), privacy: .public)s / raw=\(String(format: "%.2f", rawSeconds), privacy: .public)s (p15=\(String(format: "%.4f", extraction.noiseFloorRMS), privacy: .public) p90=\(String(format: "%.4f", extraction.peakSpeechRMS), privacy: .public) vadThr=\(String(format: "%.4f", extraction.effectiveThreshold), privacy: .public))")
                return nil
            }
        }

        let effectiveThreshold = isTriggerPreGate
            ? SpeakerVerificationPolicy.triggerPreGateThreshold(baseThreshold: threshold)
            : SpeakerVerificationPolicy.commitThreshold(
                baseThreshold: threshold,
                voicedDurationSeconds: voicedSeconds,
                triggerWasConfirmed: triggerWasConfirmed
            )

        let response = try await runRequest(samples: voiced) { audioPath in
            .verify(audioPath: audioPath, sampleRate: sampleRate, profile: profile, threshold: effectiveThreshold)
        }
        guard response.ok else {
            throw NSError(
                domain: "JotSpeakerHelper",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: response.error ?? "声纹校验失败"]
            )
        }
        if response.insufficientAudio == true {
            Self.logger.info("Helper reported insufficient audio (voiced=\(String(format: "%.2f", voicedSeconds), privacy: .public)s)")
            return nil
        }
        guard let matched = response.matched, let score = response.score else {
            return nil
        }

        // When someone else was speaking immediately before the owner said a trigger keyword,
        // the full 1.6s window mixes both voices. Isolate the trailing 0.80s voiced slice so the
        // owner's trigger keyword is verified cleanly without letting a non-owner downgrade duration.
        if isTriggerPreGate,
           !matched,
           let tailSlice = SpeechActivityFilter.trailingVoicedSlice(from: voiced, sampleRate: sampleRate) {
            let tailResponse = try await runRequest(samples: tailSlice) { audioPath in
                .verify(audioPath: audioPath, sampleRate: sampleRate, profile: profile, threshold: effectiveThreshold)
            }
            if tailResponse.ok,
               tailResponse.matched == true,
               let tailScore = tailResponse.score {
                let tailSeconds = Double(tailSlice.count) / Double(sampleRate)
                Self.logger.info("Speaker verify (pre-gate tail-isolated): fullScore=\(String(format: "%.3f", score), privacy: .public) tailScore=\(String(format: "%.3f", tailScore), privacy: .public) threshold=\(String(format: "%.3f", effectiveThreshold), privacy: .public) matched=true voiced=\(String(format: "%.2f", voicedSeconds), privacy: .public)s->\(String(format: "%.2f", tailSeconds), privacy: .public)s")
                return SpeakerVerificationResult(matched: true, score: tailScore, voicedDurationSeconds: tailSeconds)
            }
        }

        Self.logger.info("Speaker verify (\(isTriggerPreGate ? "pre-gate" : "commit", privacy: .public)): score=\(String(format: "%.3f", score), privacy: .public) threshold=\(String(format: "%.3f", effectiveThreshold), privacy: .public) matched=\(matched, privacy: .public) voiced=\(String(format: "%.2f", voicedSeconds), privacy: .public)s (p15=\(String(format: "%.4f", extraction.noiseFloorRMS), privacy: .public) p90=\(String(format: "%.4f", extraction.peakSpeechRMS), privacy: .public) vadThr=\(String(format: "%.4f", extraction.effectiveThreshold), privacy: .public))")
        return SpeakerVerificationResult(matched: matched, score: score, voicedDurationSeconds: voicedSeconds)
    }

    // MARK: - Helper Subprocess Lifecycle

    private func runRequest(
        samples: [Float],
        makeRequest: @escaping @Sendable (String) -> SpeakerHelperRequest
    ) async throws -> SpeakerHelperResponse {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("jot-sv-\(UUID().uuidString).f32")
                defer { try? FileManager.default.removeItem(at: tmpURL) }

                do {
                    try PCMFloatFileCodec.write(samples, to: tmpURL)
                    let request = makeRequest(tmpURL.path)
                    let response = try self.sendToHelperLocked(request)
                    continuation.resume(returning: response)
                } catch {
                    Self.logger.error("Helper request failed: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func sendToHelperLocked(_ request: SpeakerHelperRequest) throws -> SpeakerHelperResponse {
        do {
            return try performSingleExchangeLocked(request)
        } catch {
            // Helper may have just exited right at its idle timeout; retry once on a fresh worker.
            terminateHelperLocked()
            return try performSingleExchangeLocked(request)
        }
    }

    private func performSingleExchangeLocked(_ request: SpeakerHelperRequest) throws -> SpeakerHelperResponse {
        try ensureHelperRunningLocked()

        guard let stdinHandle, let stdoutHandle else {
            throw NSError(
                domain: "JotSpeakerHelper",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "声纹辅助进程通信通道不可用"]
            )
        }

        let payload = try JSONEncoder().encode(request)
        var lineData = payload
        lineData.append(UInt8(ascii: "\n"))
        try stdinHandle.write(contentsOf: lineData)

        let responseLine = try readLine(from: stdoutHandle)
        guard let lineDataOut = responseLine.data(using: .utf8) else {
            throw NSError(
                domain: "JotSpeakerHelper",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "声纹辅助进程返回了无效响应"]
            )
        }
        return try JSONDecoder().decode(SpeakerHelperResponse.self, from: lineDataOut)
    }

    private func ensureHelperRunningLocked() throws {
        if let proc = helperProcess, proc.isRunning {
            return
        }
        terminateHelperLocked()

        let helperURL = try Self.locateHelperExecutable()
        let process = Process()
        process.executableURL = helperURL
        process.arguments = ["--idle-timeout", String(format: "%.0f", idleTimeoutSeconds)]

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        self.helperProcess = process
        self.stdinHandle = inPipe.fileHandleForWriting
        self.stdoutHandle = outPipe.fileHandleForReading
        Self.logger.info("Spawned ephemeral JotSpeakerHelper (pid=\(process.processIdentifier, privacy: .public))")
    }

    private func terminateHelperLocked() {
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil

        if let proc = helperProcess, proc.isRunning {
            proc.terminate()
        }
        helperProcess = nil
    }

    private func readLine(from handle: FileHandle) throws -> String {
        var data = Data()
        while true {
            guard let chunk = try handle.read(upToCount: 1), !chunk.isEmpty else {
                if data.isEmpty {
                    throw NSError(
                        domain: "JotSpeakerHelper",
                        code: 5,
                        userInfo: [NSLocalizedDescriptionKey: "声纹辅助进程已结束"]
                    )
                }
                break
            }
            if chunk[0] == UInt8(ascii: "\n") {
                break
            }
            data.append(chunk)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func locateHelperExecutable() throws -> URL {
        var candidates: [URL] = []

        let contentsURL = Bundle.main.bundleURL.appendingPathComponent("Contents", isDirectory: true)
        candidates.append(contentsURL.appendingPathComponent("Helpers/JotSpeakerHelper"))

        if let execURL = Bundle.main.executableURL {
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("JotSpeakerHelper")
            candidates.append(sibling)
        }

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent(".build/debug/JotSpeakerHelper"))
        candidates.append(cwd.appendingPathComponent(".build/release/JotSpeakerHelper"))

        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }

        throw NSError(
            domain: "JotSpeakerHelper",
            code: 6,
            userInfo: [NSLocalizedDescriptionKey: "未找到声纹辅助程序 JotSpeakerHelper，请重新打包应用。"]
        )
    }
}
