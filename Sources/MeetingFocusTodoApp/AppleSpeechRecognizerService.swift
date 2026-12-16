import AVFoundation
import Darwin
import Foundation
import MeetingFocusTodoCore
import OSLog
import Speech

enum SpeechServiceError: LocalizedError {
    case microphonePermissionDenied
    case speechPermissionDenied
    case speechPermissionRestricted
    case recognizerUnavailable(String)
    case onDeviceRecognitionUnsupported(String)
    case invalidAudioInputFormat
    case audioConverterUnavailable
    case audioEngineFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "未获得麦克风权限。请前往「系统设置 → 隐私与安全性 → 麦克风」允许本应用访问麦克风。"
        case .speechPermissionDenied:
            return "未获得语音识别权限。请前往「系统设置 → 隐私与安全性 → 语音识别」允许本应用。"
        case .speechPermissionRestricted:
            return "当前设备限制了系统语音识别功能。"
        case .recognizerUnavailable(let locale):
            return "本机语音识别器（\(locale)）当前不可用。"
        case .onDeviceRecognitionUnsupported(let locale):
            return "当前语言（\(locale)）未安装离线语音模型，请在系统设置中启用对应语言。"
        case .invalidAudioInputFormat:
            return "未检测到可用的麦克风输入设备，请检查音频输入设置。"
        case .audioConverterUnavailable:
            return "无法初始化麦克风音频采样率转换器。"
        case .audioEngineFailed(let detail):
            return "音频采集启动失败：\(detail)"
        }
    }
}

struct SpeechRecognitionOptions: Sendable {
    let localeIdentifier: String
    let requireOnDevice: Bool
    let contextualStrings: [String]
}

// MARK: - Thread-Safe Audio Bridges

private final class LegacyRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var audioLevel: Float = 0

    func swapRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) -> SFSpeechAudioBufferRecognitionRequest? {
        lock.lock()
        defer { lock.unlock() }
        let previous = request
        request = newRequest
        return previous
    }

    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer, level: Float) {
        lock.lock()
        let activeRequest = request
        audioLevel = level
        lock.unlock()
        activeRequest?.append(buffer)
    }

    func currentAudioLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return audioLevel
    }

    func resetAudioLevel() {
        lock.lock()
        defer { lock.unlock() }
        audioLevel = 0
    }
}

@available(macOS 26.0, *)
private final class AnalyzerAudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private let ringBuffer: AudioRingBuffer
    private var audioLevel: Float = 0

    init(ringBuffer: AudioRingBuffer) {
        self.ringBuffer = ringBuffer
    }

    func configure(
        sourceFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation
    ) throws {
        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw SpeechServiceError.audioConverterUnavailable
        }
        lock.lock()
        let previous = self.continuation
        self.converter = converter
        self.targetFormat = targetFormat
        self.continuation = continuation
        lock.unlock()
        previous?.finish()
    }

    func processInputBuffer(_ inputBuffer: AVAudioPCMBuffer, level: Float) {
        autoreleasepool {
            lock.lock()
            self.audioLevel = level
            let converter = self.converter
            let targetFormat = self.targetFormat
            let continuation = self.continuation
            lock.unlock()

            guard let converter, let targetFormat, let continuation else { return }

            let ratio = targetFormat.sampleRate / max(1.0, inputBuffer.format.sampleRate)
            let outCapacity = max(AVAudioFrameCount(64), AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 64)
            guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                return
            }

            var supplied = false
            var conversionError: NSError?
            converter.convert(to: convertedBuffer, error: &conversionError) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return inputBuffer
            }

            if conversionError == nil, convertedBuffer.frameLength > 0 {
                appendToRingBuffer(convertedBuffer)
                continuation.yield(AnalyzerInput(buffer: convertedBuffer))
            }
        }
    }

    private func appendToRingBuffer(_ buffer: AVAudioPCMBuffer) {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }

        if let int16Ptr = buffer.int16ChannelData?[0] {
            ringBuffer.append(int16Pointer: int16Ptr, count: frameCount)
        } else if let floatPtr = buffer.floatChannelData?[0] {
            ringBuffer.append(floatPointer: floatPtr, count: frameCount)
        }
    }

    func stop() {
        lock.lock()
        let previous = self.continuation
        self.continuation = nil
        self.converter = nil
        self.targetFormat = nil
        self.audioLevel = 0
        lock.unlock()
        previous?.finish()
    }

    func currentAudioLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return audioLevel
    }
}

// MARK: - Unified Apple Speech Service

@MainActor
final class AppleSpeechRecognizerService {
    private static let logger = Logger(subsystem: "com.local.MeetingFocusTodo", category: "AppleSpeechService")

    var onTranscript: ((String, Int) -> Void)?
    var onSessionEnded: ((Int) -> Void)?
    var onError: ((String) -> Void)?

    private enum BackendMode {
        case none
        case speechAnalyzer
        case legacySFSpeech
    }

    private var backendMode: BackendMode = .none
    private var audioEngine: AVAudioEngine?
    private var audioRingBuffer: AudioRingBuffer?
    private var currentOptions: SpeechRecognitionOptions?
    private var isListening = false
    private var isTapInstalled = false
    nonisolated(unsafe) private var configChangeObserver: NSObjectProtocol?

    // macOS 26+ SpeechAnalyzer state
    private var analyzerSinkBox: AnyObject?
    private var analyzerResultTask: Task<Void, Never>?
    private var analyzerStopAction: (() async -> Void)?
    private var transcriptAccumulator = StreamingTranscriptAccumulator()

    // Legacy SFSpeechRecognizer state (macOS 14-15 fallback)
    private let legacyRequestBox = LegacyRequestBox()
    private var legacyRecognizer: SFSpeechRecognizer?
    private var legacyRecognitionTask: SFSpeechRecognitionTask?
    private var legacyRestartWorkItem: DispatchWorkItem?
    private var legacyConsecutiveErrorCount: Int = 0

    private(set) var currentSessionID: Int = 0
    private(set) var currentSessionStartedAt: Date = Date()
    private(set) var activeEngineDescription: String = ""

    var requiresPeriodicIdleRotation: Bool {
        backendMode == .legacySFSpeech
    }

    deinit {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func currentAudioLevel() -> Float {
        guard isListening else { return 0 }
        if #available(macOS 26.0, *), let sink = analyzerSinkBox as? AnalyzerAudioSink {
            return sink.currentAudioLevel()
        }
        return legacyRequestBox.currentAudioLevel()
    }

    func recentAudioSamples(seconds: Double) -> [Float] {
        audioRingBuffer?.recentSamples(seconds: seconds) ?? []
    }

    func recentAudioSamples(durationSeconds: Double, endingSecondsAgo: Double) -> [Float] {
        audioRingBuffer?.recentSamples(durationSeconds: durationSeconds, endingSecondsAgo: endingSecondsAgo) ?? []
    }

    func start(options: SpeechRecognitionOptions) async throws {
        Self.logger.info("Starting local speech recognition for locale \(options.localeIdentifier, privacy: .public)")

        try await requestMicrophonePermissionIfNeeded()

        stop()
        self.currentOptions = options

        if #available(macOS 26.0, *) {
            do {
                try await startSpeechAnalyzerBackend(options: options)
                observeAudioConfigurationChanges()
                return
            } catch {
                Self.logger.error("SpeechAnalyzer start failed, checking legacy fallback: \(error.localizedDescription, privacy: .public)")
                // If SpeechAnalyzer failed due to audio input hardware, surface directly instead of masking
                if error is SpeechServiceError {
                    throw error
                }
            }
        }

        try await startLegacySFSpeechBackend(options: options)
        observeAudioConfigurationChanges()
    }

    func updateOptions(_ options: SpeechRecognitionOptions) {
        let localeChanged = currentOptions?.localeIdentifier != options.localeIdentifier
        self.currentOptions = options
        guard isListening else { return }

        if backendMode == .speechAnalyzer {
            if localeChanged {
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.start(options: options)
                    } catch {
                        self.onError?(error.localizedDescription)
                    }
                }
            }
            return
        }

        let locale = Locale(identifier: options.localeIdentifier)
        if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable {
            self.legacyRecognizer = recognizer
        }
        rotateSession()
    }

    func rotateSession() {
        guard isListening else { return }
        if backendMode == .speechAnalyzer {
            transcriptAccumulator.markShouldResetSession()
            currentSessionID = transcriptAccumulator.sessionID
            return
        }

        Self.logger.debug("Rotating legacy speech recognition session from id=\(self.currentSessionID, privacy: .public)")
        legacyRestartWorkItem?.cancel()
        legacyRestartWorkItem = nil
        startNewLegacyRecognitionTask()
    }

    func notifyStateMachineIdle(_ isIdle: Bool) {
        guard backendMode == .speechAnalyzer else { return }
        transcriptAccumulator.completePendingResetIfIdle(isIdle: isIdle)
        currentSessionID = transcriptAccumulator.sessionID
    }

    func stop() {
        Self.logger.info("Stopping speech recognition (mode=\(String(describing: self.backendMode), privacy: .public))")
        isListening = false
        legacyRestartWorkItem?.cancel()
        legacyRestartWorkItem = nil

        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }

        if #available(macOS 26.0, *), let sink = analyzerSinkBox as? AnalyzerAudioSink {
            sink.stop()
        }
        analyzerSinkBox = nil
        analyzerResultTask?.cancel()
        analyzerResultTask = nil
        let stopAction = analyzerStopAction
        analyzerStopAction = nil
        if let stopAction {
            Task { await stopAction() }
        }

        let oldRequest = legacyRequestBox.swapRequest(nil)
        oldRequest?.endAudio()
        legacyRequestBox.resetAudioLevel()
        legacyRecognitionTask?.cancel()
        legacyRecognitionTask = nil
        legacyConsecutiveErrorCount = 0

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
        audioRingBuffer = nil
        backendMode = .none
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - macOS 26+ SpeechAnalyzer Backend (Offline, No Siri/Dictation Required)

    @available(macOS 26.0, *)
    private func startSpeechAnalyzerBackend(options: SpeechRecognitionOptions) async throws {
        let requestedLocale = Locale(identifier: options.localeIdentifier)
        guard let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw SpeechServiceError.recognizerUnavailable(options.localeIdentifier)
        }

        let transcriber = SpeechTranscriber(locale: supportedLocale, preset: .progressiveTranscription)

        let installedLocales = await SpeechTranscriber.installedLocales
        let isInstalled = installedLocales.contains { $0.identifier == supportedLocale.identifier }
        if !isInstalled {
            Self.logger.info("Requesting on-device SpeechTranscriber asset download for \(supportedLocale.identifier, privacy: .public)")
            if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await installRequest.downloadAndInstall()
            } else {
                throw SpeechServiceError.onDeviceRecognitionUnsupported(options.localeIdentifier)
            }
        }

        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechServiceError.audioConverterUnavailable
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let sourceFormat = inputNode.outputFormat(forBus: 0)
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
            throw SpeechServiceError.invalidAudioInputFormat
        }

        let (inputStream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let ringBuffer = AudioRingBuffer(sampleRate: 16_000, maxDurationSeconds: 12.0)
        let sink = AnalyzerAudioSink(ringBuffer: ringBuffer)
        try sink.configure(sourceFormat: sourceFormat, targetFormat: targetFormat, continuation: continuation)

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.start(inputSequence: inputStream)

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: sourceFormat) { buffer, _ in
            let level = Self.computeNormalizedRMS(buffer: buffer)
            sink.processInputBuffer(buffer, level: level)
        }
        isTapInstalled = true

        engine.prepare()
        do {
            try engine.start()
            self.audioEngine = engine
            self.audioRingBuffer = ringBuffer
        } catch {
            sink.stop()
            inputNode.removeTap(onBus: 0)
            isTapInstalled = false
            await analyzer.cancelAndFinishNow()
            throw SpeechServiceError.audioEngineFailed(error.localizedDescription)
        }

        transcriptAccumulator.resetAll()
        currentSessionID = transcriptAccumulator.sessionID
        currentSessionStartedAt = Date()
        analyzerSinkBox = sink
        backendMode = .speechAnalyzer
        activeEngineDescription = "本机离线 SpeechAnalyzer（\(supportedLocale.identifier)）"
        isListening = true

        analyzerStopAction = {
            await analyzer.cancelAndFinishNow()
        }

        analyzerResultTask = Task { @MainActor [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self, self.isListening else { break }
                    let segmentText = String(result.text.characters)
                    let update = self.transcriptAccumulator.receive(segmentText: segmentText, isFinal: result.isFinal)
                    self.currentSessionID = update.sessionID
                    self.onTranscript?(update.transcript, update.sessionID)
                }
            } catch is CancellationError {
                // Normal stop
            } catch {
                guard let self, self.isListening else { return }
                Self.logger.error("SpeechTranscriber stream error: \(error.localizedDescription, privacy: .public)")
                self.onError?("离线语音转写异常中断：\(error.localizedDescription)")
            }
        }

        Self.logger.info("SpeechAnalyzer started cleanly for \(supportedLocale.identifier, privacy: .public) (targetFormat=\(Int(targetFormat.sampleRate), privacy: .public)Hz ch=\(targetFormat.channelCount, privacy: .public) fmt=\(targetFormat.commonFormat.rawValue, privacy: .public))")
    }

    // MARK: - Legacy SFSpeechRecognizer Fallback (macOS 14-15)

    private func startLegacySFSpeechBackend(options: SpeechRecognitionOptions) async throws {
        try await requestLegacySpeechPermissionIfNeeded()

        let locale = Locale(identifier: options.localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw SpeechServiceError.recognizerUnavailable(options.localeIdentifier)
        }

        if options.requireOnDevice, !recognizer.supportsOnDeviceRecognition {
            throw SpeechServiceError.onDeviceRecognitionUnsupported(options.localeIdentifier)
        }

        self.legacyRecognizer = recognizer
        self.backendMode = .legacySFSpeech
        self.activeEngineDescription = "系统 SFSpeechRecognizer（\(options.localeIdentifier)）"
        self.isListening = true
        self.legacyConsecutiveErrorCount = 0

        try startLegacyAudioEngine()
        startNewLegacyRecognitionTask()
    }

    private func startLegacyAudioEngine() throws {
        let engine = audioEngine ?? AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechServiceError.invalidAudioInputFormat
        }

        if isTapInstalled {
            inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }

        let box = self.legacyRequestBox
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            let level = Self.computeNormalizedRMS(buffer: buffer)
            box.appendAudioBuffer(buffer, level: level)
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

    private func startNewLegacyRecognitionTask() {
        guard isListening, let recognizer = legacyRecognizer, let options = currentOptions else {
            return
        }

        currentSessionID += 1
        currentSessionStartedAt = Date()
        let sessionID = currentSessionID

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        newRequest.addsPunctuation = true
        newRequest.contextualStrings = options.contextualStrings
        newRequest.taskHint = .dictation
        if options.requireOnDevice || recognizer.supportsOnDeviceRecognition {
            newRequest.requiresOnDeviceRecognition = true
        }

        let previousTask = legacyRecognitionTask
        let previousRequest = legacyRequestBox.swapRequest(newRequest)
        previousRequest?.endAudio()
        previousTask?.cancel()

        legacyRecognitionTask = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let nsError = error as NSError?
            let errorDomain = nsError?.domain
            let errorCode = nsError?.code
            let errorDescription = nsError?.localizedDescription

            Task { @MainActor [weak self] in
                guard let self, self.isListening, sessionID == self.currentSessionID else {
                    return
                }

                if let transcript, !transcript.isEmpty {
                    self.legacyConsecutiveErrorCount = 0
                    self.onTranscript?(transcript, sessionID)
                }

                if let errorCode {
                    Self.logger.error("Legacy speech error domain=\(errorDomain ?? "", privacy: .public) code=\(errorCode, privacy: .public): \(errorDescription ?? "", privacy: .public)")

                    // Code 201 ("Siri and Dictation are disabled") is permanent until user changes System Settings
                    if errorCode == 201 {
                        self.stop()
                        self.onError?("系统 Siri 与听写均已关闭，旧版语音引擎不可用。请在「系统设置 → 键盘 → 听写」中开启听写。")
                        return
                    }

                    self.legacyConsecutiveErrorCount += 1
                    if self.legacyConsecutiveErrorCount >= 4 {
                        self.stop()
                        self.onError?("语音识别连续失败（\(errorDescription ?? "未知错误")），已停止监听。")
                        return
                    }
                }

                if isFinal || errorCode != nil {
                    self.onSessionEnded?(sessionID)
                    self.scheduleLegacySessionRecovery()
                }
            }
        }
    }

    private func scheduleLegacySessionRecovery() {
        guard isListening, backendMode == .legacySFSpeech else { return }
        legacyRestartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isListening, self.backendMode == .legacySFSpeech else { return }
                if !(self.audioEngine?.isRunning ?? false) {
                    do {
                        try self.startLegacyAudioEngine()
                    } catch {
                        self.onError?(error.localizedDescription)
                        return
                    }
                }
                self.startNewLegacyRecognitionTask()
            }
        }
        legacyRestartWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    // MARK: - Permissions & Audio Device Changes

    private func requestMicrophonePermissionIfNeeded() async throws {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch micStatus {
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
    }

    private func requestLegacySpeechPermissionIfNeeded() async throws {
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        switch speechStatus {
        case .authorized:
            break
        case .notDetermined:
            let newStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
            if newStatus == .restricted {
                throw SpeechServiceError.speechPermissionRestricted
            } else if newStatus != .authorized {
                throw SpeechServiceError.speechPermissionDenied
            }
        case .restricted:
            throw SpeechServiceError.speechPermissionRestricted
        case .denied:
            throw SpeechServiceError.speechPermissionDenied
        @unknown default:
            throw SpeechServiceError.speechPermissionDenied
        }
    }

    private func observeAudioConfigurationChanges() {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        guard let engine = audioEngine else { return }
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening, let options = self.currentOptions else { return }
                Self.logger.info("Audio device configuration changed; restarting local speech capture")
                do {
                    try await self.start(options: options)
                } catch {
                    self.onError?(error.localizedDescription)
                }
            }
        }
    }

    nonisolated private static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

        var sum: Float = 0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameLength))
        return min(1.0, max(0.0, rms * 10.0))
    }
}
