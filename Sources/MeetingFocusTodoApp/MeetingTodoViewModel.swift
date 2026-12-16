import AppKit
import Darwin
import Foundation
import MeetingFocusTodoCore
import OSLog

enum DocumentViewMode: String, CaseIterable {
    case checklist = "清单"
    case markdown = "原文"
}

@MainActor
final class MeetingTodoViewModel {
    private static let logger = Logger(subsystem: "com.local.MeetingFocusTodo", category: "MeetingTodoViewModel")
    private static let idleSessionRotationSeconds: TimeInterval = 45.0

    var onStateChanged: (() -> Void)?
    var onAudioLevelChanged: ((Float) -> Void)?
    var onEnrollmentChanged: (() -> Void)?

    private(set) var configuration: AppConfiguration
    private(set) var markdownText: String = ""
    private(set) var viewMode: DocumentViewMode = .checklist
    private(set) var isListening: Bool = false
    private(set) var capturePhase: CapturePhase = .idle
    private(set) var isCaptureConfirmedByOwner: Bool = false
    private(set) var audioLevel: Float = 0
    private(set) var statusMessage: String = "未启动语音监听"
    var errorMessage: String? {
        didSet {
            if oldValue != errorMessage { notifyStateChanged() }
        }
    }
    private(set) var lastSavedNotice: String?
    private(set) var showsNoticeInCompactMode: Bool = false

    // Voiceprint state
    private(set) var voiceprintProfile: VoiceprintProfile?
    private(set) var isEnrollingVoiceprint: Bool = false
    private(set) var isProcessingVoiceprint: Bool = false
    private(set) var enrollmentElapsedSeconds: Double = 0
    let enrollmentTargetSeconds: Double = 6.0
    private(set) var enrollmentAudioLevel: Float = 0
    private(set) var voiceprintFeedbackMessage: String?
    private(set) var voiceprintErrorMessage: String?
    private(set) var lastDiagnosticSpeakerScore: Float?

    var isSpeakerVerificationActive: Bool {
        configuration.speakerVerificationEnabled && voiceprintProfile != nil
    }

    private let configStore: ConfigurationStore
    private let markdownStore: MarkdownFileStoring
    private let voiceprintStore: VoiceprintStore
    private let speechService: AppleSpeechRecognizerService
    private let speakerCoordinator: SpeakerVerificationCoordinator
    private var enrollmentRecorder: VoiceprintEnrollmentRecorder?

    private var stateMachine: VoiceTodoStateMachine
    private var tickTimer: Timer?
    private var enrollmentTimer: Timer?
    private var saveWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var listeningActivityToken: NSObjectProtocol?
    private var lastPrewarmTranscript: String = ""
    private var isStartingListening: Bool = false
    private var wasListeningBeforeEnrollment: Bool = false
    private var ticksSincePressureRelief: Int = 0

    private var activeCaptureToken: UUID?
    private var activeCaptureKeyword: String?
    private var activeCaptureStartedAt: Date?
    private var activeCaptureLastSpeechAt: Date?
    private var deferredPreGateWaiting: Bool = false
    private var isTriggerStronglyConfirmed: Bool = false
    private var lastCapturedTextLength: Int = 0
    private var lastConfirmedOwnerContent: String = ""
    private var lastMidCaptureCheckAt: Date?
    private var lastMidCaptureCheckedContent: String = ""
    private var midCaptureConsecutiveLowCount: Int = 0
    private var isMidCaptureCheckInFlight: Bool = false

    var visibleChecklistBlocks: [MarkdownDocumentBlock] {
        MarkdownTodoDocument.parseVisibleChecklistBlocks(from: markdownText)
    }

    var compactChecklistPreview: CompactChecklistPreview {
        MarkdownTodoDocument.compactChecklistPreview(from: markdownText, limit: 2)
    }

    var isCompactMode: Bool {
        configuration.compactMode
    }

    var todoSummary: (open: Int, completed: Int) {
        let items = MarkdownTodoDocument.parseTodoItems(from: markdownText)
        let completed = items.filter(\.isCompleted).count
        return (items.count - completed, completed)
    }

    var markdownFileName: String {
        URL(fileURLWithPath: (configuration.markdownFilePath as NSString).expandingTildeInPath).lastPathComponent
    }

    init(
        configStore: ConfigurationStore = ConfigurationStore(),
        markdownStore: MarkdownFileStoring = LocalMarkdownFileStore(),
        voiceprintStore: VoiceprintStore = VoiceprintStore(),
        speechService: AppleSpeechRecognizerService = AppleSpeechRecognizerService(),
        speakerCoordinator: SpeakerVerificationCoordinator = SpeakerVerificationCoordinator()
    ) {
        self.configStore = configStore
        self.markdownStore = markdownStore
        self.voiceprintStore = voiceprintStore
        self.speechService = speechService
        self.speakerCoordinator = speakerCoordinator

        let loadedConfig = configStore.load()
        self.configuration = loadedConfig
        self.voiceprintProfile = voiceprintStore.load()
        self.stateMachine = VoiceTodoStateMachine(
            triggerKeywords: loadedConfig.triggerKeywords,
            stopKeywords: loadedConfig.stopKeywords,
            silenceTimeoutSeconds: loadedConfig.silenceTimeoutSeconds
        )

        bindSpeechCallbacks()
        loadMarkdownFromDisk()
    }

    deinit {
        if let token = listeningActivityToken {
            ProcessInfo.processInfo.endActivity(token)
        }
    }

    func setViewMode(_ mode: DocumentViewMode) {
        guard viewMode != mode else { return }
        viewMode = mode
        notifyStateChanged()
    }

    // MARK: - Listening Controls

    func toggleListening() {
        if isListening {
            stopListening()
        } else {
            Task {
                await startListening()
            }
        }
    }

    func startListening() async {
        guard !isListening, !isStartingListening, !isEnrollingVoiceprint else { return }
        isStartingListening = true
        defer { isStartingListening = false }

        errorMessage = nil
        statusMessage = "正在请求权限并启动本地语音识别…"

        let options = SpeechRecognitionOptions(
            localeIdentifier: configuration.localeIdentifier,
            requireOnDevice: configuration.requireOnDeviceRecognition,
            contextualStrings: configuration.triggerKeywords + configuration.stopKeywords
        )

        do {
            try await speechService.start(options: options)
            isListening = true
            capturePhase = .idle
            isCaptureConfirmedByOwner = false
            lastPrewarmTranscript = ""
            statusMessage = "监听中"
            beginListeningActivity()
            startTickTimer()
            notifyStateChanged()
        } catch {
            isListening = false
            endListeningActivity()
            stopTickTimer()
            errorMessage = error.localizedDescription
            statusMessage = "未能启动语音监听"
            Self.logger.error("Failed to start listening: \(error.localizedDescription, privacy: .public)")
            notifyStateChanged()
        }
    }

    func stopListening() {
        if case .capturing = stateMachine.phase, isCaptureConfirmedByOwner {
            let event = stateMachine.finishCurrentCapture(now: Date())
            handleStateMachineEvent(event, allowSessionRotation: false, isManualFinish: true)
        } else {
            _ = stateMachine.cancelCurrentCapture()
        }

        speechService.stop()
        speakerCoordinator.shutdown()
        endListeningActivity()
        stopTickTimer()
        isListening = false
        capturePhase = .idle
        lastPrewarmTranscript = ""
        resetCaptureTrackingState()
        audioLevel = 0
        statusMessage = "已暂停监听"
        onAudioLevelChanged?(0)
        notifyStateChanged()
    }

    func finishCaptureNow() {
        let event = stateMachine.finishCurrentCapture(now: Date())
        handleStateMachineEvent(event, allowSessionRotation: true, isManualFinish: true)
    }

    func cancelCaptureNow() {
        resetCaptureTrackingState()
        let event = stateMachine.cancelCurrentCapture()
        handleStateMachineEvent(event, allowSessionRotation: true, isManualFinish: false)
    }

    // MARK: - Voiceprint Enrollment

    func startVoiceprintEnrollment() async {
        guard !isEnrollingVoiceprint, !isProcessingVoiceprint else { return }
        voiceprintErrorMessage = nil
        voiceprintFeedbackMessage = nil

        wasListeningBeforeEnrollment = isListening
        if isListening {
            stopListening()
        }

        let recorder = VoiceprintEnrollmentRecorder()
        self.enrollmentRecorder = recorder

        do {
            try await recorder.start()
            isEnrollingVoiceprint = true
            enrollmentElapsedSeconds = 0
            enrollmentAudioLevel = 0
            onEnrollmentChanged?()

            enrollmentTimer?.invalidate()
            enrollmentTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isEnrollingVoiceprint else { return }
                    self.enrollmentElapsedSeconds += 0.1
                    self.enrollmentAudioLevel = self.enrollmentRecorder?.currentAudioLevel() ?? 0
                    self.onEnrollmentChanged?()
                    if self.enrollmentElapsedSeconds >= self.enrollmentTargetSeconds {
                        await self.finishVoiceprintEnrollment()
                    }
                }
            }
        } catch {
            self.enrollmentRecorder = nil
            voiceprintErrorMessage = error.localizedDescription
            onEnrollmentChanged?()
            restoreListeningAfterEnrollmentIfNeeded()
        }
    }

    func finishVoiceprintEnrollment() async {
        guard isEnrollingVoiceprint else { return }
        enrollmentTimer?.invalidate()
        enrollmentTimer = nil
        isEnrollingVoiceprint = false
        enrollmentAudioLevel = 0

        let samples = enrollmentRecorder?.finishAndCollectSamples() ?? []
        enrollmentRecorder = nil
        isProcessingVoiceprint = true
        voiceprintFeedbackMessage = "正在本地提取你的声音特征…"
        onEnrollmentChanged?()

        do {
            let profile = try await speakerCoordinator.enroll(samples: samples, sampleRate: 16_000)
            speakerCoordinator.shutdown()
            try voiceprintStore.save(profile)
            voiceprintProfile = profile

            var updated = configuration
            updated.speakerVerificationEnabled = true
            applyConfiguration(updated, reloadMarkdown: false)

            voiceprintErrorMessage = nil
            voiceprintFeedbackMessage = "声音录入完成（\(profile.sampleCount) 段样本），已开启「只听我说」。"
            NSSound(named: NSSound.Name("Glass"))?.play()
        } catch {
            speakerCoordinator.shutdown()
            voiceprintFeedbackMessage = nil
            voiceprintErrorMessage = error.localizedDescription
        }

        isProcessingVoiceprint = false
        onEnrollmentChanged?()
        notifyStateChanged()
        restoreListeningAfterEnrollmentIfNeeded()
    }

    func cancelVoiceprintEnrollment() {
        enrollmentTimer?.invalidate()
        enrollmentTimer = nil
        enrollmentRecorder?.stopAndDiscard()
        enrollmentRecorder = nil
        isEnrollingVoiceprint = false
        enrollmentElapsedSeconds = 0
        enrollmentAudioLevel = 0
        voiceprintFeedbackMessage = nil
        onEnrollmentChanged?()
        restoreListeningAfterEnrollmentIfNeeded()
    }

    func clearVoiceprint() {
        do {
            try voiceprintStore.delete()
            voiceprintProfile = nil
            speakerCoordinator.shutdown()

            var updated = configuration
            updated.speakerVerificationEnabled = false
            applyConfiguration(updated, reloadMarkdown: false)

            voiceprintErrorMessage = nil
            voiceprintFeedbackMessage = "已清除声音样本，当前会识别麦克风听到的所有声音。"
            onEnrollmentChanged?()
            notifyStateChanged()
        } catch {
            voiceprintErrorMessage = "清除声纹失败：\(error.localizedDescription)"
            onEnrollmentChanged?()
        }
    }

    private func restoreListeningAfterEnrollmentIfNeeded() {
        guard wasListeningBeforeEnrollment else { return }
        wasListeningBeforeEnrollment = false
        Task {
            await startListening()
        }
    }

    // MARK: - Markdown Operations

    func loadMarkdownFromDisk() {
        do {
            markdownText = try markdownStore.load(from: configuration.markdownFilePath)
            errorMessage = nil
            notifyStateChanged()
        } catch {
            errorMessage = "读取 Markdown 文件失败：\(error.localizedDescription)"
        }
    }

    func handleManualMarkdownEdit(_ newValue: String) {
        guard newValue != markdownText else { return }
        markdownText = newValue
        scheduleDebouncedSave()
        // Note: do NOT re-render the text editor itself while user is typing; just update count/header quietly.
        notifyStateChanged()
    }

    func toggleTodo(atLineIndex lineIndex: Int) {
        let updated = MarkdownTodoDocument.toggleTodo(in: markdownText, atLineIndex: lineIndex)
        guard updated != markdownText else { return }
        markdownText = updated
        saveMarkdownImmediately()
        notifyStateChanged()
    }

    func setTodoPriority(atLineIndex lineIndex: Int, priority: TodoPriority) {
        let updated = MarkdownTodoDocument.setTodoPriority(
            in: markdownText,
            atLineIndex: lineIndex,
            priority: priority
        )
        guard updated != markdownText else { return }
        markdownText = updated
        saveMarkdownImmediately()
        notifyStateChanged()
    }

    func addManualTodo(_ rawText: String, priority: TodoPriority) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        markdownText = MarkdownTodoDocument.appendTodo(
            to: markdownText,
            content: trimmed,
            priority: priority,
            timestamp: Date(),
            includeTimestamp: configuration.includeTimestamp
        )
        saveMarkdownImmediately()
        showTemporaryNotice("已添加 [\(priority.label)]：\(trimmed)", showInCompactMode: false)
    }

    func copyMarkdownToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(markdownText, forType: .string)
        showTemporaryNotice("已复制全部内容")
    }

    func revealMarkdownInFinder() {
        let expanded = (configuration.markdownFilePath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        if !FileManager.default.fileExists(atPath: url.path) {
            saveMarkdownImmediately()
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func chooseMarkdownFile(completion: (() -> Void)? = nil) {
        let panel = NSSavePanel()
        panel.title = "选择或新建 Markdown 待办文件"
        panel.nameFieldStringValue = markdownFileName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true

        let currentDir = URL(fileURLWithPath: (configuration.markdownFilePath as NSString).expandingTildeInPath)
            .deletingLastPathComponent()
        panel.directoryURL = currentDir

        if panel.runModal() == .OK, let selectedURL = panel.url {
            var targetURL = selectedURL
            if targetURL.pathExtension.isEmpty {
                targetURL = targetURL.appendingPathExtension("md")
            }
            var updatedConfig = configuration
            updatedConfig.markdownFilePath = targetURL.path
            applyConfiguration(updatedConfig, reloadMarkdown: true)
            showTemporaryNotice("已切换文档：\(targetURL.lastPathComponent)")
            completion?()
        }
    }

    func createNewMeetingDocument() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let fileName = "会议待办-\(formatter.string(from: Date())).md"
        let currentDir = URL(fileURLWithPath: (configuration.markdownFilePath as NSString).expandingTildeInPath)
            .deletingLastPathComponent()
        let newPath = currentDir.appendingPathComponent(fileName).path

        var updatedConfig = configuration
        updatedConfig.markdownFilePath = newPath
        applyConfiguration(updatedConfig, reloadMarkdown: false)

        let dateHeader = DateFormatter()
        dateHeader.dateFormat = "yyyy-MM-dd HH:mm"
        markdownText = "# 会议关注待办（\(dateHeader.string(from: Date()))）\n\n"
        saveMarkdownImmediately()
        showTemporaryNotice("已新建文档：\(fileName)")
    }

    // MARK: - Configuration Updates

    func toggleAlwaysOnTop() {
        var updated = configuration
        updated.alwaysOnTop.toggle()
        applyConfiguration(updated, reloadMarkdown: false)
    }

    func toggleCompactMode() {
        var updated = configuration
        updated.compactMode.toggle()
        if updated.compactMode && viewMode != .checklist {
            viewMode = .checklist
        }
        applyConfiguration(updated, reloadMarkdown: false)
    }

    func applyConfiguration(_ newConfig: AppConfiguration, reloadMarkdown: Bool = false) {
        let pathChanged = newConfig.markdownFilePath != configuration.markdownFilePath
        let speechConfigChanged =
            newConfig.triggerKeywords != configuration.triggerKeywords ||
            newConfig.stopKeywords != configuration.stopKeywords ||
            newConfig.localeIdentifier != configuration.localeIdentifier ||
            newConfig.requireOnDeviceRecognition != configuration.requireOnDeviceRecognition

        configuration = newConfig
        stateMachine.triggerKeywords = newConfig.triggerKeywords
        stateMachine.stopKeywords = newConfig.stopKeywords
        stateMachine.silenceTimeoutSeconds = newConfig.silenceTimeoutSeconds

        do {
            try configStore.save(newConfig)
        } catch {
            errorMessage = "保存设置失败：\(error.localizedDescription)"
        }

        if reloadMarkdown || pathChanged {
            loadMarkdownFromDisk()
        }

        if isListening && speechConfigChanged {
            speechService.updateOptions(
                SpeechRecognitionOptions(
                    localeIdentifier: newConfig.localeIdentifier,
                    requireOnDevice: newConfig.requireOnDeviceRecognition,
                    contextualStrings: newConfig.triggerKeywords + newConfig.stopKeywords
                )
            )
        }

        notifyStateChanged()
    }

    // MARK: - Private Wiring & Real-Time Speaker Verification

    private func bindSpeechCallbacks() {
        speechService.onTranscript = { [weak self] transcript, sessionID in
            guard let self else { return }
            let wasIdle = (self.stateMachine.phase == .idle)
            let event = self.stateMachine.processTranscript(transcript, sessionID: sessionID, now: Date())
            if case .none = event,
               self.stateMachine.phase == .idle,
               self.isSpeakerVerificationActive,
               transcript != self.lastPrewarmTranscript {
                self.lastPrewarmTranscript = transcript
                if KeywordMatcher.endsWithTriggerPrefix(in: transcript, keywords: self.configuration.triggerKeywords) {
                    self.speakerCoordinator.prewarmIfNeeded()
                }
            }
            self.handleStateMachineEvent(
                event,
                allowSessionRotation: true,
                isManualFinish: false,
                transitionedFromIdle: wasIdle
            )
            self.speechService.notifyStateMachineIdle(self.stateMachine.phase == .idle)
        }

        speechService.onSessionEnded = { [weak self] _ in
            guard let self else { return }
            let event = self.stateMachine.handleSessionEnded(now: Date())
            self.handleStateMachineEvent(event, allowSessionRotation: false, isManualFinish: false)
        }

        speechService.onError = { [weak self] message in
            guard let self else { return }
            self.errorMessage = message
            self.isListening = false
            self.capturePhase = .idle
            self.isCaptureConfirmedByOwner = false
            self.audioLevel = 0
            self.endListeningActivity()
            self.stopTickTimer()
            self.statusMessage = "语音监听已停止"
            self.onAudioLevelChanged?(0)
            self.notifyStateChanged()
        }
    }

    private func startTickTimer() {
        stopTickTimer()
        ticksSincePressureRelief = 0
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                let level = self.speechService.currentAudioLevel()
                if abs(level - self.audioLevel) > 0.015 || (level == 0 && self.audioLevel != 0) {
                    self.audioLevel = level
                    self.onAudioLevelChanged?(level)
                }

                let now = Date()
                let event = self.stateMachine.tick(now: now)
                if case .none = event {
                    // Nothing changed — avoid touching UI completely!
                } else {
                    self.handleStateMachineEvent(event, allowSessionRotation: true, isManualFinish: false)
                }
                self.speechService.notifyStateMachineIdle(self.stateMachine.phase == .idle)

                if self.speechService.requiresPeriodicIdleRotation,
                   case .idle = self.stateMachine.phase,
                   now.timeIntervalSince(self.speechService.currentSessionStartedAt) >= Self.idleSessionRotationSeconds {
                    self.speechService.rotateSession()
                }

                // Periodically return freed heap pages to macOS every ~15s during long meetings
                self.ticksSincePressureRelief += 1
                if self.ticksSincePressureRelief >= 75 {
                    self.ticksSincePressureRelief = 0
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
        }
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handleStateMachineEvent(
        _ event: StateMachineEvent,
        allowSessionRotation: Bool,
        isManualFinish: Bool,
        transitionedFromIdle: Bool = false
    ) {
        let phaseChanged = (capturePhase != stateMachine.phase)
        capturePhase = stateMachine.phase

        switch event {
        case .none:
            if phaseChanged { notifyStateChanged() }

        case .startedCapturing(let keyword):
            Self.logger.info("StateMachine: startedCapturing (priority=\(self.configuration.priority(forTriggerKeyword: keyword).label, privacy: .public))")
            beginCaptureTracking(keyword: keyword, initialContentLength: 0)

        case .updatedCapture(let keyword, let content):
            if transitionedFromIdle || keyword != activeCaptureKeyword {
                Self.logger.info("StateMachine: startedCapturing+content (priority=\(self.configuration.priority(forTriggerKeyword: keyword).label, privacy: .public), chars=\(content.count, privacy: .public))")
                beginCaptureTracking(keyword: keyword, initialContentLength: content.count)
            } else {
                let now = Date()
                if content.count != lastCapturedTextLength {
                    lastCapturedTextLength = content.count
                    activeCaptureLastSpeechAt = now
                }
                if deferredPreGateWaiting,
                   let token = activeCaptureToken,
                   let startedAt = activeCaptureStartedAt,
                   now.timeIntervalSince(startedAt) >= 1.1,
                   content.count >= 3 {
                    deferredPreGateWaiting = false
                    evaluateTriggerPreGate(
                        token: token,
                        windowSeconds: min(3.8, now.timeIntervalSince(startedAt) + 1.0),
                        allowDefer: false
                    )
                }
                if isCaptureConfirmedByOwner {
                    let priority = configuration.priority(forTriggerKeyword: keyword)
                    statusMessage = "正在记录 \(priority.label)…"
                    notifyStateChanged()

                    if isSpeakerVerificationActive,
                       !deferredPreGateWaiting,
                       !isMidCaptureCheckInFlight,
                       let token = activeCaptureToken,
                       content != lastMidCaptureCheckedContent,
                       !content.isEmpty,
                       now.timeIntervalSince(lastMidCaptureCheckAt ?? activeCaptureStartedAt ?? now) >= 1.5 {
                        evaluateMidCaptureSpeaker(
                            token: token,
                            keyword: keyword,
                            contentSnapshot: content
                        )
                    }
                }
            }

        case .committed(let todo, let shouldResetSession):
            Self.logger.info("StateMachine: committed (chars=\(todo.content.count, privacy: .public), strongConfirm=\(self.isTriggerStronglyConfirmed, privacy: .public), visible=\(self.isCaptureConfirmedByOwner, privacy: .public), manual=\(isManualFinish, privacy: .public))")
            let captureStartedAt = activeCaptureStartedAt
            let lastSpeechAt = activeCaptureLastSpeechAt
            let confirmedTrigger = isTriggerStronglyConfirmed
            resetCaptureTrackingState()

            if allowSessionRotation && shouldResetSession && isListening {
                speechService.rotateSession()
            }

            if isManualFinish || !isSpeakerVerificationActive {
                commitVerifiedTodo(todo)
            } else if let profile = voiceprintProfile {
                notifyStateChanged()
                verifyAndCommitTodo(
                    todo,
                    captureStartedAt: captureStartedAt,
                    lastSpeechAt: lastSpeechAt,
                    confirmedTrigger: confirmedTrigger,
                    profile: profile
                )
            }

        case .cancelledEmpty:
            Self.logger.info("StateMachine: cancelledEmpty (wasConfirmed=\(self.isCaptureConfirmedByOwner, privacy: .public))")
            resetCaptureTrackingState()
            statusMessage = isListening ? "监听中" : "已暂停监听"
            if allowSessionRotation && isListening {
                speechService.rotateSession()
            }
            notifyStateChanged()
        }
    }

    private func resetCaptureTrackingState() {
        activeCaptureToken = nil
        activeCaptureKeyword = nil
        activeCaptureStartedAt = nil
        activeCaptureLastSpeechAt = nil
        deferredPreGateWaiting = false
        isTriggerStronglyConfirmed = false
        lastCapturedTextLength = 0
        isCaptureConfirmedByOwner = false
        lastConfirmedOwnerContent = ""
        lastMidCaptureCheckAt = nil
        lastMidCaptureCheckedContent = ""
        midCaptureConsecutiveLowCount = 0
        isMidCaptureCheckInFlight = false
    }

    private func beginCaptureTracking(keyword: String, initialContentLength: Int) {
        let token = UUID()
        let now = Date()
        let wasAlreadyVisible = isCaptureConfirmedByOwner
        activeCaptureToken = token
        activeCaptureKeyword = keyword
        activeCaptureStartedAt = now
        activeCaptureLastSpeechAt = now
        deferredPreGateWaiting = false
        isTriggerStronglyConfirmed = false
        lastCapturedTextLength = initialContentLength
        lastConfirmedOwnerContent = ""
        lastMidCaptureCheckAt = now
        lastMidCaptureCheckedContent = ""
        midCaptureConsecutiveLowCount = 0
        isMidCaptureCheckInFlight = false

        let priority = configuration.priority(forTriggerKeyword: keyword)
        statusMessage = "已命中 \(priority.label)…"

        guard isSpeakerVerificationActive, voiceprintProfile != nil else {
            isCaptureConfirmedByOwner = true
            isTriggerStronglyConfirmed = true
            NSSound(named: NSSound.Name("Tink"))?.play()
            notifyStateChanged()
            return
        }

        // Keep capture UI hidden on fresh trigger (or preserve existing visible strip when switching priority)
        // until ephemeral 3D-Speaker helper evaluates the trigger pre-gate.
        isCaptureConfirmedByOwner = wasAlreadyVisible
        if wasAlreadyVisible {
            notifyStateChanged()
        }
        let preGateWindow = initialContentLength == 0 ? 1.6 : 2.0
        evaluateTriggerPreGate(token: token, windowSeconds: preGateWindow, allowDefer: true)
    }

    private func evaluateMidCaptureSpeaker(
        token: UUID,
        keyword: String,
        contentSnapshot: String
    ) {
        guard isSpeakerVerificationActive, let profile = voiceprintProfile else { return }
        isMidCaptureCheckInFlight = true
        lastMidCaptureCheckAt = Date()
        lastMidCaptureCheckedContent = contentSnapshot
        let recentSamples = speechService.recentAudioSamples(durationSeconds: 1.6, endingSecondsAgo: 0)
        let threshold = configuration.speakerSimilarityThreshold

        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.activeCaptureToken == token {
                    self.isMidCaptureCheckInFlight = false
                }
            }
            do {
                guard let result = try await self.speakerCoordinator.verify(
                    samples: recentSamples,
                    against: profile,
                    threshold: threshold,
                    isTriggerPreGate: true
                ) else {
                    return
                }
                guard self.activeCaptureToken == token else { return }

                let decision = SpeakerVerificationPolicy.evaluateMidCaptureSegment(
                    score: result.score,
                    voicedDurationSeconds: result.voicedDurationSeconds,
                    baseThreshold: threshold,
                    consecutiveLowCount: self.midCaptureConsecutiveLowCount
                )
                switch decision {
                case .ownerConfirmed:
                    self.midCaptureConsecutiveLowCount = 0
                    self.lastConfirmedOwnerContent = contentSnapshot
                    self.lastDiagnosticSpeakerScore = result.score

                case .uncertain:
                    let preGate = SpeakerVerificationPolicy.triggerPreGateThreshold(baseThreshold: threshold)
                    if result.voicedDurationSeconds >= 0.90 && result.score < preGate {
                        self.midCaptureConsecutiveLowCount += 1
                    }
                    Self.logger.info("Mid-capture speaker uncertain (score=\(result.score, privacy: .public), voiced=\(result.voicedDurationSeconds, privacy: .public)s, lowStreak=\(self.midCaptureConsecutiveLowCount, privacy: .public))")

                case .interruptNonOwner:
                    let confirmedText = self.lastConfirmedOwnerContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    Self.logger.info("Mid-capture interrupted by non-owner (score=\(result.score, privacy: .public), voiced=\(result.voicedDurationSeconds, privacy: .public)s, savedOwnerChars=\(confirmedText.count, privacy: .public))")
                    self.resetCaptureTrackingState()
                    _ = self.stateMachine.cancelCurrentCapture()
                    self.capturePhase = self.stateMachine.phase
                    self.speechService.rotateSession()
                    if !confirmedText.isEmpty {
                        self.commitVerifiedTodo(
                            CapturedTodo(keyword: keyword, content: confirmedText, capturedAt: Date())
                        )
                    } else {
                        self.statusMessage = self.isListening ? "监听中" : "已暂停监听"
                        self.showTemporaryNotice("已过滤他人声音", duration: 2.5)
                    }
                }
            } catch {
                Self.logger.error("Mid-capture speaker check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func beginListeningActivity() {
        guard listeningActivityToken == nil else { return }
        listeningActivityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Live local voice keyword listening"
        )
    }

    private func endListeningActivity() {
        if let token = listeningActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            listeningActivityToken = nil
        }
    }

    private func evaluateTriggerPreGate(token: UUID, windowSeconds: Double, allowDefer: Bool) {
        guard isSpeakerVerificationActive, let profile = voiceprintProfile else { return }
        let triggerSamples = speechService.recentAudioSamples(durationSeconds: windowSeconds, endingSecondsAgo: 0)
        let threshold = configuration.speakerSimilarityThreshold

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.speakerCoordinator.verify(
                    samples: triggerSamples,
                    against: profile,
                    threshold: threshold,
                    isTriggerPreGate: true
                )
                guard self.activeCaptureToken == token else { return }

                if let result {
                    self.lastDiagnosticSpeakerScore = result.score
                    let decision = SpeakerVerificationPolicy.evaluateTriggerPreGate(
                        score: result.score,
                        voicedDurationSeconds: result.voicedDurationSeconds,
                        baseThreshold: threshold
                    )
                    switch decision {
                    case .confirmedOwner:
                        let newlyShown = !self.isCaptureConfirmedByOwner
                        self.isCaptureConfirmedByOwner = true
                        self.isTriggerStronglyConfirmed = true
                        self.deferredPreGateWaiting = false
                        if newlyShown {
                            NSSound(named: NSSound.Name("Tink"))?.play()
                        }
                        self.notifyStateChanged()

                    case .deferForMoreSpeech where allowDefer:
                        self.deferredPreGateWaiting = true
                        Self.logger.info("Deferred low-score short pre-gate (score=\(result.score, privacy: .public), voiced=\(result.voicedDurationSeconds, privacy: .public)s); keeping UI hidden pending more speech")

                    case .deferForMoreSpeech, .rejectNonOwner:
                        let wasVisible = self.isCaptureConfirmedByOwner
                        Self.logger.info("Rejected non-owner trigger (score=\(result.score, privacy: .public), baseThreshold=\(threshold, privacy: .public), wasVisible=\(wasVisible, privacy: .public))")
                        self.resetCaptureTrackingState()
                        _ = self.stateMachine.cancelCurrentCapture()
                        self.capturePhase = self.stateMachine.phase
                        self.speechService.rotateSession()
                        if wasVisible {
                            self.showTemporaryNotice("已过滤他人声音", duration: 2.5)
                        } else {
                            self.notifyStateChanged()
                        }
                    }
                } else if allowDefer {
                    self.deferredPreGateWaiting = true
                    Self.logger.info("Deferred trigger pre-gate (<0.40s voiced); awaiting more speech")
                } else {
                    self.deferredPreGateWaiting = false
                }
            } catch {
                self.errorMessage = "声纹校验失败：\(error.localizedDescription)"
            }
        }
    }

    private func verifyAndCommitTodo(
        _ todo: CapturedTodo,
        captureStartedAt: Date?,
        lastSpeechAt: Date?,
        confirmedTrigger: Bool,
        profile: VoiceprintProfile
    ) {
        let now = Date()
        let start = captureStartedAt ?? now
        let speechEnd = max(start, lastSpeechAt ?? now)
        let rawTailSilence = now.timeIntervalSince(speechEnd)
        let trailingSilence = rawTailSilence >= 1.2 ? min(3.5, rawTailSilence - 0.5) : 0.0
        let spokenDuration = max(2.2, speechEnd.timeIntervalSince(start) + 1.4)
        let windowSeconds = min(9.0, spokenDuration)

        var samples = speechService.recentAudioSamples(
            durationSeconds: windowSeconds,
            endingSecondsAgo: trailingSilence
        )
        // Safe fallback: if trimmed slice has too little voiced energy, use untrimmed full window
        let trimmedVoiced = SpeechActivityFilter.extractVoicedSamples(
            from: samples,
            sampleRate: 16_000,
            rmsThreshold: 0.005,
            hangoverFrames: 4,
            noiseFloorMultiplier: 1.9
        )
        if trimmedVoiced.count < 8_000 && trailingSilence > 0 {
            samples = speechService.recentAudioSamples(
                durationSeconds: min(9.0, max(2.8, now.timeIntervalSince(start) + 1.2)),
                endingSecondsAgo: 0
            )
        }
        let threshold = configuration.speakerSimilarityThreshold

        Task { [weak self] in
            guard let self else { return }
            do {
                if let result = try await self.speakerCoordinator.verify(
                    samples: samples,
                    against: profile,
                    threshold: threshold,
                    isTriggerPreGate: false,
                    triggerWasConfirmed: confirmedTrigger
                ) {
                    self.lastDiagnosticSpeakerScore = result.score
                    if result.matched {
                        Self.logger.info("Verified owner commit (score=\(result.score, privacy: .public), baseThreshold=\(threshold, privacy: .public), trimmedTail=\(trailingSilence, privacy: .public)s)")
                        self.commitVerifiedTodo(todo)
                    } else {
                        Self.logger.info("Blocked non-owner todo commit (score=\(result.score, privacy: .public), baseThreshold=\(threshold, privacy: .public), confirmedTrigger=\(confirmedTrigger, privacy: .public), trimmedTail=\(trailingSilence, privacy: .public)s)")
                        self.showTemporaryNotice("已过滤他人声音", duration: 2.5)
                    }
                } else if confirmedTrigger {
                    Self.logger.info("Commit verify insufficient audio but trigger was confirmed; committing todo")
                    self.commitVerifiedTodo(todo)
                } else {
                    Self.logger.info("Dropped commit due to insufficient voiced audio (<0.35s) and unconfirmed trigger")
                    self.showTemporaryNotice("已过滤他人声音", duration: 2.5)
                }
            } catch {
                self.errorMessage = "声纹校验失败：\(error.localizedDescription)"
            }
        }
    }

    private func commitVerifiedTodo(_ todo: CapturedTodo) {
        let priority = configuration.priority(forTriggerKeyword: todo.keyword)
        markdownText = MarkdownTodoDocument.appendTodo(
            to: markdownText,
            content: todo.content,
            priority: priority,
            timestamp: todo.capturedAt,
            includeTimestamp: configuration.includeTimestamp
        )
        saveMarkdownImmediately()
        statusMessage = isListening ? "监听中" : "已暂停监听"
        showTemporaryNotice("已记录 [\(priority.label)]：\(todo.content)", showInCompactMode: false)
        if configuration.playCompletionSound {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    private func scheduleDebouncedSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.saveMarkdownImmediately()
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func saveMarkdownImmediately() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        do {
            try markdownStore.save(markdownText, to: configuration.markdownFilePath)
            errorMessage = nil
        } catch {
            errorMessage = "写入 Markdown 文件失败：\(error.localizedDescription)"
        }
    }

    private func showTemporaryNotice(
        _ message: String,
        duration: TimeInterval = 3.5,
        showInCompactMode: Bool = true
    ) {
        lastSavedNotice = message
        showsNoticeInCompactMode = showInCompactMode
        notifyStateChanged()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            if self?.lastSavedNotice == message {
                self?.lastSavedNotice = nil
                self?.showsNoticeInCompactMode = false
                self?.notifyStateChanged()
            }
        }
    }

    private func notifyStateChanged() {
        onStateChanged?()
    }
}
