import Darwin
import Foundation
import MeetingFocusTodoCore
import SpeakerVerificationSherpa

/// Ephemeral out-of-process speaker verification worker.
/// Loads original FP32 3D-Speaker CAM++ (via sherpa-onnx + kaldi-native-fbank) on demand and exits cleanly
/// after `idleTimeoutSeconds` of inactivity so the main Jot app stays well under 30 MB physical footprint.
@main
struct JotSpeakerHelperMain {
    static func main() {
        let idleTimeoutSeconds = parseIdleTimeout(arguments: CommandLine.arguments) ?? 8.0
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let extractor: SherpaSpeakerExtractor
        do {
            extractor = try SherpaSpeakerExtractor(numThreads: 2)
        } catch {
            // If extractor fails to load, answer any incoming request with error and exit
            while let line = readLineWithTimeout(seconds: 1.0) {
                if line.isEmpty { continue }
                writeResponse(SpeakerHelperResponse(ok: false, error: error.localizedDescription), encoder: encoder)
                break
            }
            return
        }

        while let line = readLineWithTimeout(seconds: idleTimeoutSeconds) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            guard let data = trimmed.data(using: .utf8),
                  let request = try? decoder.decode(SpeakerHelperRequest.self, from: data) else {
                writeResponse(SpeakerHelperResponse(ok: false, error: "无法解析声纹请求"), encoder: encoder)
                continue
            }

            let response = autoreleasepool {
                handle(request: request, extractor: extractor)
            }
            writeResponse(response, encoder: encoder)
        }
    }

    private static func handle(
        request: SpeakerHelperRequest,
        extractor: SherpaSpeakerExtractor
    ) -> SpeakerHelperResponse {
        switch request {
        case .enroll(let audioPath, let sampleRate):
            do {
                let samples = try PCMFloatFileCodec.read(from: URL(fileURLWithPath: audioPath))
                let voiced = SpeechActivityFilter.extractVoicedSamples(
                    from: samples,
                    sampleRate: sampleRate,
                    rmsThreshold: 0.005,
                    hangoverFrames: 4
                )
                guard voiced.count >= Int(Double(sampleRate) * 1.5) else {
                    return SpeakerHelperResponse(ok: false, error: SpeakerExtractorError.insufficientAudio.localizedDescription)
                }

                let clips = SpeechActivityFilter.splitForEnrollment(
                    voicedSamples: voiced,
                    sampleRate: sampleRate,
                    segmentSeconds: 2.5,
                    maxSegments: 3
                )
                let embeddings = try clips.map {
                    try extractor.extractEmbedding(from: $0, sampleRate: sampleRate)
                }
                guard let profile = SpeakerSimilarity.buildProfile(
                    from: embeddings,
                    modelName: extractor.modelName
                ) else {
                    return SpeakerHelperResponse(ok: false, error: SpeakerExtractorError.extractorInitFailed.localizedDescription)
                }

                return SpeakerHelperResponse(ok: true, profile: profile)
            } catch {
                return SpeakerHelperResponse(ok: false, error: error.localizedDescription)
            }

        case .verify(let audioPath, let sampleRate, let profile, let threshold):
            do {
                // Samples arriving from SpeakerVerificationCoordinator are already VAD-filtered;
                // do NOT run VAD a second time (double-VAD can drop soft speech syllables).
                let samples = try PCMFloatFileCodec.read(from: URL(fileURLWithPath: audioPath))
                guard samples.count >= Int(Double(sampleRate) * 0.35) else {
                    return SpeakerHelperResponse(ok: true, insufficientAudio: true)
                }

                let embedding = try extractor.extractEmbedding(from: samples, sampleRate: sampleRate)
                let result = SpeakerSimilarity.verify(embedding: embedding, against: profile, threshold: threshold)
                return SpeakerHelperResponse(ok: true, matched: result.matched, score: result.score)
            } catch {
                return SpeakerHelperResponse(ok: false, error: error.localizedDescription)
            }
        }
    }

    private static func writeResponse(_ response: SpeakerHelperResponse, encoder: JSONEncoder) {
        guard let data = try? encoder.encode(response),
              let line = String(data: data, encoding: .utf8) else {
            return
        }
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private static func parseIdleTimeout(arguments: [String]) -> Double? {
        guard let idx = arguments.firstIndex(of: "--idle-timeout"),
              idx + 1 < arguments.count,
              let value = Double(arguments[idx + 1]),
              value > 0 else {
            return nil
        }
        return value
    }

    /// Reads one newline-terminated line from stdin, returning `nil` on EOF or after `seconds` of idle timeout.
    private static func readLineWithTimeout(seconds: Double) -> String? {
        var buffer = Data()
        let deadline = Date().addingTimeInterval(seconds)

        while true {
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1000.0))
            if remainingMs == 0 && buffer.isEmpty {
                return nil
            }

            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let pollResult = poll(&pfd, 1, remainingMs)
            if pollResult == 0 {
                return buffer.isEmpty ? nil : String(data: buffer, encoding: .utf8)
            }
            if pollResult < 0 {
                if errno == EINTR { continue }
                return nil
            }

            var byte: UInt8 = 0
            let n = read(STDIN_FILENO, &byte, 1)
            if n <= 0 {
                return buffer.isEmpty ? nil : String(data: buffer, encoding: .utf8)
            }
            if byte == UInt8(ascii: "\n") {
                return String(data: buffer, encoding: .utf8) ?? ""
            }
            buffer.append(byte)
        }
    }
}
