import AVFoundation
import Foundation
import MeetingFocusTodoCore

private final class EnrollmentCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var samples: [Float] = []
    private var level: Float = 0

    func configure(sourceFormat: AVAudioFormat, targetFormat: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw SpeechServiceError.audioConverterUnavailable
        }
        lock.lock()
        self.converter = converter
        self.targetFormat = targetFormat
        self.samples = []
        self.samples.reserveCapacity(16_000 * 10)
        self.level = 0
        lock.unlock()
    }

    func append(inputBuffer: AVAudioPCMBuffer, level: Float) {
        lock.lock()
        self.level = level
        let converter = self.converter
        let targetFormat = self.targetFormat
        lock.unlock()

        guard let converter, let targetFormat else { return }

        let ratio = targetFormat.sampleRate / max(1.0, inputBuffer.format.sampleRate)
        let outCapacity = max(AVAudioFrameCount(64), AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 64)
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { return }

        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard error == nil, converted.frameLength > 0, let ptr = converted.floatChannelData?[0] else {
            return
        }

        let chunk = Array(UnsafeBufferPointer(start: ptr, count: Int(converted.frameLength)))
        lock.lock()
        self.samples.append(contentsOf: chunk)
        lock.unlock()
    }

    func snapshotSamples() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    func currentLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return level
    }

    func reset() {
        lock.lock()
        self.converter = nil
        self.targetFormat = nil
        self.samples = []
        self.level = 0
        lock.unlock()
    }
}

@MainActor
final class VoiceprintEnrollmentRecorder {
    private var audioEngine: AVAudioEngine?
    private let box = EnrollmentCaptureBox()
    private var isTapInstalled = false

    func start() async throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            let granted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { allowed in
                    continuation.resume(returning: allowed)
                }
            }
            if !granted {
                throw SpeechServiceError.microphonePermissionDenied
            }
        case .denied, .restricted:
            throw SpeechServiceError.microphonePermissionDenied
        @unknown default:
            throw SpeechServiceError.microphonePermissionDenied
        }

        stopAndDiscard()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let sourceFormat = inputNode.outputFormat(forBus: 0)
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
            throw SpeechServiceError.invalidAudioInputFormat
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            throw SpeechServiceError.audioConverterUnavailable
        }

        try box.configure(sourceFormat: sourceFormat, targetFormat: targetFormat)

        let captureBox = self.box
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: sourceFormat) { buffer, _ in
            let level = Self.computeNormalizedRMS(buffer: buffer)
            captureBox.append(inputBuffer: buffer, level: level)
        }
        isTapInstalled = true

        engine.prepare()
        do {
            try engine.start()
            self.audioEngine = engine
        } catch {
            inputNode.removeTap(onBus: 0)
            isTapInstalled = false
            throw SpeechServiceError.audioEngineFailed(error.localizedDescription)
        }
    }

    func currentAudioLevel() -> Float {
        box.currentLevel()
    }

    func finishAndCollectSamples() -> [Float] {
        let collected = box.snapshotSamples()
        stopAndDiscard()
        return collected
    }

    func stopAndDiscard() {
        if let engine = audioEngine {
            if isTapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                isTapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
            engine.reset()
        }
        audioEngine = nil
        box.reset()
    }

    nonisolated private static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<frameLength {
            let s = channelData[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(frameLength))
        return min(1.0, max(0.0, rms * 10.0))
    }
}
