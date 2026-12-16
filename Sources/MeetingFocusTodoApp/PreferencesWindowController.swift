import AppKit
import MeetingFocusTodoCore

@MainActor
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    private let viewModel: MeetingTodoViewModel
    private let onClosed: () -> Void

    // Voiceprint controls
    private let speakerToggle = NSSwitch()
    private let voiceprintActionBox = NSView()
    private let voiceprintFeedbackLabel = makeEditorialLabel("", font: EditorialPalette.captionFont, color: EditorialPalette.accent, wraps: true)
    private let voiceprintErrorLabel = makeEditorialLabel("", font: EditorialPalette.captionFont, color: EditorialPalette.danger, wraps: true)
    private let thresholdSlider = NSSlider(value: 0.48, minValue: 0.30, maxValue: 0.75, target: nil, action: nil)
    private let thresholdValueLabel = makeEditorialLabel("0.48", font: EditorialPalette.monoSmallFont, color: EditorialPalette.ink)
    private let thresholdNoteLabel = makeEditorialLabel("", font: EditorialPalette.captionFont, color: EditorialPalette.muted, wraps: true)

    // Enrollment live subviews
    private var enrollmentProgress: NSProgressIndicator?
    private var enrollmentTimeLabel: NSTextField?
    private var enrollmentEarlyFinishBtn: EditorialActionButton?

    // Keyword controls
    private let p0Field = PreferencesWindowController.makeTextField(placeholder: "特别关注, 重点关注")
    private let p1Field = PreferencesWindowController.makeTextField(placeholder: "需要关注")
    private let p2Field = PreferencesWindowController.makeTextField(placeholder: "记一下")
    private let stopField = PreferencesWindowController.makeTextField(placeholder: "记录结束, 结束记录, 好了")
    private let silenceSlider = NSSlider(value: 2.5, minValue: 1.0, maxValue: 6.0, target: nil, action: nil)
    private let silenceValueLabel = makeEditorialLabel("2.5 s", font: EditorialPalette.monoSmallFont, color: EditorialPalette.ink)
    private let completionSoundToggle = NSSwitch()
    private let onDeviceToggle = NSSwitch()

    // Document controls
    private let timestampToggle = NSSwitch()
    private let pathLabel = makeEditorialLabel("", font: EditorialPalette.monoSmallFont, color: EditorialPalette.muted)

    // Window controls
    private let alwaysOnTopToggle = NSSwitch()
    private let opacitySlider = NSSlider(value: 0.96, minValue: 0.70, maxValue: 1.0, target: nil, action: nil)
    private let opacityValueLabel = makeEditorialLabel("96%", font: EditorialPalette.monoSmallFont, color: EditorialPalette.ink)

    init(viewModel: MeetingTodoViewModel, onClosed: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onClosed = onClosed

        let styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 630),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = "偏好设置"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = EditorialPalette.paper
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.initialFirstResponder = nil
        window.center()

        super.init(window: window)
        window.delegate = self

        setupUI()
        loadFromConfiguration()
        syncVoiceprintSection()

        viewModel.onEnrollmentChanged = { [weak self] in
            self?.syncVoiceprintSection()
        }
    }

    required init?(coder: NSCoder) { nil }

    func showPreferences(relativeTo parentWindow: NSWindow?) {
        if let parent = parentWindow, let window {
            let parentFrame = parent.frame
            let x = parentFrame.midX - window.frame.width / 2
            let y = parentFrame.midY - window.frame.height / 2
            window.setFrameOrigin(NSPoint(x: x, y: y))
            window.level = parent.level == .floating ? .floating : .normal
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
    }

    // MARK: - UI Construction

    private func setupUI() {
        guard let window else { return }
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.wantsLayer = true
        root.layer?.backgroundColor = EditorialPalette.paper.cgColor
        window.contentView = root

        // Masthead
        let masthead = NSView()
        masthead.translatesAutoresizingMaskIntoConstraints = false

        let wordmark = makeEditorialLabel("Jot", font: EditorialPalette.wordmarkFont, color: EditorialPalette.ink)
        let titleLabel = makeEditorialLabel("偏好设置", font: NSFont.systemFont(ofSize: 13, weight: .medium), color: EditorialPalette.muted)
        let leftStack = NSStackView(views: [wordmark, titleLabel])
        leftStack.orientation = .horizontal
        leftStack.alignment = .firstBaseline
        leftStack.spacing = 8
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let doneButton = EditorialActionButton(title: "完成", style: .solidInk, cornerRadius: EditorialPalette.radiusSharp, height: 28, horizontalPadding: 14)
        doneButton.onClick = { [weak self] in self?.saveAndClose() }

        masthead.addSubview(leftStack)
        masthead.addSubview(doneButton)
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: masthead.leadingAnchor, constant: 20),
            leftStack.topAnchor.constraint(equalTo: masthead.topAnchor, constant: 26),
            leftStack.bottomAnchor.constraint(equalTo: masthead.bottomAnchor, constant: -12),
            doneButton.trailingAnchor.constraint(equalTo: masthead.trailingAnchor, constant: -20),
            doneButton.centerYAnchor.constraint(equalTo: leftStack.centerYAnchor)
        ])

        let heavyRule = EditorialRuleView(color: EditorialPalette.ink, height: EditorialPalette.ruleHeavyWidth)

        // Scrollable form body
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let docView = FlippedView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        let formStack = NSStackView()
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 18
        formStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(formStack)
        scrollView.documentView = docView

        root.addSubview(masthead)
        root.addSubview(heavyRule)
        root.addSubview(scrollView)

        NSLayoutConstraint.activate([
            masthead.topAnchor.constraint(equalTo: root.topAnchor),
            masthead.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            masthead.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            heavyRule.topAnchor.constraint(equalTo: masthead.bottomAnchor),
            heavyRule.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            heavyRule.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            scrollView.topAnchor.constraint(equalTo: heavyRule.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),

            formStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 16),
            formStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -20),
            formStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
            formStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20)
        ])

        let sections: [NSView] = [
            buildVoiceprintSection(),
            EditorialRuleView(color: EditorialPalette.rule, height: 1),
            buildKeywordsSection(),
            EditorialRuleView(color: EditorialPalette.rule, height: 1),
            buildDocumentSection(),
            EditorialRuleView(color: EditorialPalette.rule, height: 1),
            buildWindowSection()
        ]
        for s in sections {
            formStack.addArrangedSubview(s)
            s.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
        }
    }

    private func buildVoiceprintSection() -> NSView {
        let stack = makeSectionStack()
        stack.addArrangedSubview(makeSectionHeader("只听我说", detail: "本地声音识别，过滤会议他人与外放回声"))

        let toggleRow = makeSwitchRow("开启「只听我说」（仅记录本人发言）", toggle: speakerToggle)
        stack.addArrangedSubview(toggleRow)
        toggleRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        voiceprintActionBox.translatesAutoresizingMaskIntoConstraints = false
        voiceprintActionBox.wantsLayer = true
        voiceprintActionBox.layer?.backgroundColor = EditorialPalette.paperWell.cgColor
        stack.addArrangedSubview(voiceprintActionBox)
        voiceprintActionBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        voiceprintFeedbackLabel.isHidden = true
        voiceprintErrorLabel.isHidden = true
        stack.addArrangedSubview(voiceprintFeedbackLabel)
        stack.addArrangedSubview(voiceprintErrorLabel)
        voiceprintFeedbackLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        voiceprintErrorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        thresholdSlider.target = self
        thresholdSlider.action = #selector(thresholdChanged)
        let thresholdRow = makeSliderRow(title: "匹配阈值", width: 72, slider: thresholdSlider, valueLabel: thresholdValueLabel)
        stack.addArrangedSubview(thresholdRow)
        thresholdRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(thresholdNoteLabel)
        thresholdNoteLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func buildKeywordsSection() -> NSView {
        let stack = makeSectionStack()
        stack.addArrangedSubview(makeSectionHeader("口令与断句", detail: "逗号或换行分隔，落笔时不保留触发词"))

        for (label, color, field) in [
            ("P0", EditorialPalette.priorityP0, p0Field),
            ("P1", EditorialPalette.priorityP1, p1Field),
            ("P2", EditorialPalette.priorityP2, p2Field)
        ] {
            let row = makeFlagInputRow(label: label, color: color, field: field)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let stopLabel = makeEditorialLabel("结束口令", font: NSFont.systemFont(ofSize: 12.5), color: EditorialPalette.inkBody)
        stopLabel.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let stopRow = NSStackView(views: [stopLabel, stopField])
        stopRow.orientation = .horizontal
        stopRow.alignment = .centerY
        stopRow.spacing = 10
        stack.addArrangedSubview(stopRow)
        stopRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        silenceSlider.target = self
        silenceSlider.action = #selector(silenceChanged)
        let silenceRow = makeSliderRow(title: "静默停顿", width: 60, slider: silenceSlider, valueLabel: silenceValueLabel)
        stack.addArrangedSubview(silenceRow)
        silenceRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let soundRow = makeSwitchRow("记录完成时播放提示音", toggle: completionSoundToggle)
        stack.addArrangedSubview(soundRow)
        soundRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let onDeviceRow = makeSwitchRow("强制仅使用 Mac 本机离线语音识别", toggle: onDeviceToggle)
        stack.addArrangedSubview(onDeviceRow)
        onDeviceRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func buildDocumentSection() -> NSView {
        let stack = makeSectionStack()
        stack.addArrangedSubview(makeSectionHeader("文档存储", detail: "标准 Markdown 格式，可随时用其他笔记软件打开"))

        let tsRow = makeSwitchRow("记录精确到时分秒时间戳（HH:mm:ss）", toggle: timestampToggle)
        stack.addArrangedSubview(tsRow)
        tsRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let pathBox = NSView()
        pathBox.translatesAutoresizingMaskIntoConstraints = false
        pathBox.wantsLayer = true
        pathBox.layer?.backgroundColor = EditorialPalette.paperWell.cgColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathBox.addSubview(pathLabel)
        NSLayoutConstraint.activate([
            pathLabel.topAnchor.constraint(equalTo: pathBox.topAnchor, constant: 6),
            pathLabel.bottomAnchor.constraint(equalTo: pathBox.bottomAnchor, constant: -6),
            pathLabel.leadingAnchor.constraint(equalTo: pathBox.leadingAnchor, constant: 8),
            pathLabel.trailingAnchor.constraint(equalTo: pathBox.trailingAnchor, constant: -8)
        ])

        let chooseBtn = EditorialActionButton(title: "更换路径…", style: .outlined, cornerRadius: EditorialPalette.radiusSharp, height: 26, horizontalPadding: 10)
        chooseBtn.onClick = { [weak self] in
            self?.viewModel.chooseMarkdownFile {
                self?.pathLabel.stringValue = self?.viewModel.configuration.markdownFilePath ?? ""
            }
        }

        let pathRow = NSStackView(views: [pathBox, chooseBtn])
        pathRow.orientation = .horizontal
        pathRow.alignment = .centerY
        pathRow.spacing = 10
        stack.addArrangedSubview(pathRow)
        pathRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func buildWindowSection() -> NSView {
        let stack = makeSectionStack()
        stack.addArrangedSubview(makeSectionHeader("悬浮窗与会议共享", detail: nil))

        let topRow = makeSwitchRow("窗口始终置顶在所有应用前面", toggle: alwaysOnTopToggle)
        stack.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged)
        let opacityRow = makeSliderRow(title: "不透明度", width: 60, slider: opacitySlider, valueLabel: opacityValueLabel)
        stack.addArrangedSubview(opacityRow)
        opacityRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let sharingNote = makeEditorialLabel(
            "窗口已显式允许屏幕捕获（sharingType = readOnly）。飞书会议中选择「共享桌面」或直接共享「Jot」窗口，参会人即可清晰看到当前待办。",
            font: EditorialPalette.captionFont,
            color: EditorialPalette.muted,
            wraps: true
        )
        stack.addArrangedSubview(sharingNote)
        sharingNote.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    // MARK: - Live Voiceprint Section Sync

    private func syncVoiceprintSection() {
        let hasProfile = (viewModel.voiceprintProfile != nil)
        speakerToggle.isEnabled = hasProfile
        if !hasProfile {
            speakerToggle.state = .off
        } else if !viewModel.isEnrollingVoiceprint && !viewModel.isProcessingVoiceprint {
            speakerToggle.state = viewModel.configuration.speakerVerificationEnabled ? .on : .off
        }

        // Fast-path progress update during active enrollment to avoid rebuilding subviews at 10Hz
        if viewModel.isEnrollingVoiceprint, let progress = enrollmentProgress, let timeLbl = enrollmentTimeLabel {
            progress.doubleValue = min(viewModel.enrollmentElapsedSeconds, viewModel.enrollmentTargetSeconds)
            timeLbl.stringValue = "\(String(format: "%.1f", viewModel.enrollmentElapsedSeconds))s / \(Int(viewModel.enrollmentTargetSeconds))s"
            enrollmentEarlyFinishBtn?.isHidden = viewModel.enrollmentElapsedSeconds < 2.5
            syncVoiceprintMessages()
            return
        }

        // Rebuild action box for current phase
        for sub in voiceprintActionBox.subviews { sub.removeFromSuperview() }
        enrollmentProgress = nil
        enrollmentTimeLabel = nil
        enrollmentEarlyFinishBtn = nil

        if viewModel.isEnrollingVoiceprint {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 10
            stack.translatesAutoresizingMaskIntoConstraints = false

            let hint = makeEditorialLabel("请以平时开会语速朗读：", font: EditorialPalette.captionFont, color: EditorialPalette.muted)

            let promptBox = NSView()
            promptBox.translatesAutoresizingMaskIntoConstraints = false
            promptBox.wantsLayer = true
            promptBox.layer?.backgroundColor = EditorialPalette.paperPlate.cgColor
            let bar = EditorialRuleView(color: EditorialPalette.accent, width: 3)
            let quote = makeEditorialLabel(
                "「特别关注，需要关注，记一下今天下午核对接口配置和发布清单，确认完成后同步测试同学。」",
                font: NSFont.systemFont(ofSize: 13, weight: .medium),
                color: EditorialPalette.ink,
                wraps: true
            )
            promptBox.addSubview(bar)
            promptBox.addSubview(quote)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: promptBox.topAnchor),
                bar.bottomAnchor.constraint(equalTo: promptBox.bottomAnchor),
                bar.leadingAnchor.constraint(equalTo: promptBox.leadingAnchor),
                quote.topAnchor.constraint(equalTo: promptBox.topAnchor, constant: 10),
                quote.bottomAnchor.constraint(equalTo: promptBox.bottomAnchor, constant: -10),
                quote.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 10),
                quote.trailingAnchor.constraint(equalTo: promptBox.trailingAnchor, constant: -10)
            ])

            let progress = NSProgressIndicator()
            progress.isIndeterminate = false
            progress.minValue = 0
            progress.maxValue = viewModel.enrollmentTargetSeconds
            progress.doubleValue = viewModel.enrollmentElapsedSeconds
            progress.style = .bar
            progress.translatesAutoresizingMaskIntoConstraints = false
            self.enrollmentProgress = progress

            let timeLbl = makeEditorialLabel(
                "\(String(format: "%.1f", viewModel.enrollmentElapsedSeconds))s / \(Int(viewModel.enrollmentTargetSeconds))s",
                font: EditorialPalette.monoSmallFont,
                color: EditorialPalette.muted
            )
            self.enrollmentTimeLabel = timeLbl

            let progRow = NSStackView(views: [progress, timeLbl])
            progRow.orientation = .horizontal
            progRow.alignment = .centerY
            progRow.spacing = 10

            let finishBtn = EditorialActionButton(title: "完成录入", style: .solidAccent, cornerRadius: EditorialPalette.radiusSharp, height: 26, horizontalPadding: 12)
            finishBtn.isHidden = viewModel.enrollmentElapsedSeconds < 2.5
            finishBtn.onClick = { [weak self] in
                Task { await self?.viewModel.finishVoiceprintEnrollment() }
            }
            self.enrollmentEarlyFinishBtn = finishBtn

            let cancelBtn = EditorialActionButton(title: "取消", style: .outlined, cornerRadius: EditorialPalette.radiusSharp, height: 26, horizontalPadding: 10)
            cancelBtn.onClick = { [weak self] in
                self?.viewModel.cancelVoiceprintEnrollment()
            }

            let btnRow = NSStackView(views: [finishBtn, cancelBtn])
            btnRow.orientation = .horizontal
            btnRow.spacing = 8

            stack.addArrangedSubview(hint)
            stack.addArrangedSubview(promptBox)
            stack.addArrangedSubview(progRow)
            stack.addArrangedSubview(btnRow)
            promptBox.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            progRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            voiceprintActionBox.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: voiceprintActionBox.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: voiceprintActionBox.bottomAnchor, constant: -12),
                stack.leadingAnchor.constraint(equalTo: voiceprintActionBox.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: voiceprintActionBox.trailingAnchor, constant: -12)
            ])
        } else if viewModel.isProcessingVoiceprint {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            let label = makeEditorialLabel("正在本地提取 192 维声纹特征…", font: EditorialPalette.captionFont, color: EditorialPalette.muted)
            let row = NSStackView(views: [spinner, label])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            voiceprintActionBox.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: voiceprintActionBox.topAnchor, constant: 10),
                row.bottomAnchor.constraint(equalTo: voiceprintActionBox.bottomAnchor, constant: -10),
                row.leadingAnchor.constraint(equalTo: voiceprintActionBox.leadingAnchor, constant: 10)
            ])
        } else {
            var views: [NSView] = []
            if let profile = viewModel.voiceprintProfile {
                let bar = EditorialRuleView(color: EditorialPalette.accent, width: 3)
                bar.heightAnchor.constraint(equalToConstant: 14).isActive = true
                let status = makeEditorialLabel("已录入你的声音（\(profile.sampleCount) 段样本）", font: NSFont.systemFont(ofSize: 12.5, weight: .medium), color: EditorialPalette.accent)
                let left = NSStackView(views: [bar, status])
                left.orientation = .horizontal
                left.alignment = .centerY
                left.spacing = 6
                views.append(left)
            } else {
                views.append(makeEditorialLabel("尚未录入你的声音", font: NSFont.systemFont(ofSize: 12.5), color: EditorialPalette.muted))
            }

            let spacer = NSView()
            spacer.translatesAutoresizingMaskIntoConstraints = false
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            views.append(spacer)

            let recordBtn = EditorialActionButton(
                title: viewModel.voiceprintProfile == nil ? "录制声音（6秒）" : "重新录制",
                style: .solidInk,
                cornerRadius: EditorialPalette.radiusSharp,
                height: 26,
                horizontalPadding: 11
            )
            recordBtn.onClick = { [weak self] in
                Task { await self?.viewModel.startVoiceprintEnrollment() }
            }
            views.append(recordBtn)

            if viewModel.voiceprintProfile != nil {
                let clearBtn = EditorialActionButton(title: "清除", style: .outlined, cornerRadius: EditorialPalette.radiusSharp, height: 26, horizontalPadding: 10)
                clearBtn.onClick = { [weak self] in
                    self?.viewModel.clearVoiceprint()
                    self?.speakerToggle.state = .off
                }
                views.append(clearBtn)
            }

            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            voiceprintActionBox.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: voiceprintActionBox.topAnchor, constant: 10),
                row.bottomAnchor.constraint(equalTo: voiceprintActionBox.bottomAnchor, constant: -10),
                row.leadingAnchor.constraint(equalTo: voiceprintActionBox.leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: voiceprintActionBox.trailingAnchor, constant: -10)
            ])
        }

        syncVoiceprintMessages()
    }

    private func syncVoiceprintMessages() {
        if let feedback = viewModel.voiceprintFeedbackMessage, !feedback.isEmpty {
            voiceprintFeedbackLabel.stringValue = feedback
            voiceprintFeedbackLabel.isHidden = false
        } else {
            voiceprintFeedbackLabel.isHidden = true
        }

        if let err = viewModel.voiceprintErrorMessage, !err.isEmpty {
            voiceprintErrorLabel.stringValue = err
            voiceprintErrorLabel.isHidden = false
        } else {
            voiceprintErrorLabel.isHidden = true
        }

        if let lastScore = viewModel.lastDiagnosticSpeakerScore {
            thresholdNoteLabel.stringValue = "最近一次校验得分：\(String(format: "%.2f", lastScore))（建议设为略低于本人常见得分，约 0.40~0.48）"
            thresholdNoteLabel.textColor = EditorialPalette.accent
        } else {
            thresholdNoteLabel.stringValue = "仅本地保存数学特征向量，不保留原始录音。建议阈值 0.40~0.48：误拦截自己调低，误识别他人调高。"
            thresholdNoteLabel.textColor = EditorialPalette.muted
        }
    }

    // MARK: - Helpers

    private func makeSectionStack() -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 12
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func makeSectionHeader(_ title: String, detail: String?) -> NSView {
        let titleLbl = makeEditorialLabel(title, font: EditorialPalette.sectionHeadFont, color: EditorialPalette.ink)
        var views: [NSView] = [titleLbl]
        if let detail {
            views.append(makeEditorialLabel(detail, font: EditorialPalette.captionFont, color: EditorialPalette.muted))
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }

    private func makeSwitchRow(_ title: String, toggle: NSSwitch) -> NSView {
        let lbl = makeEditorialLabel(title, font: NSFont.systemFont(ofSize: 13), color: EditorialPalette.ink)
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toggle.controlSize = .small
        let row = NSStackView(views: [lbl, spacer, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        return row
    }

    private func makeSliderRow(title: String, width: CGFloat, slider: NSSlider, valueLabel: NSTextField) -> NSView {
        let lbl = makeEditorialLabel(title, font: NSFont.systemFont(ofSize: 12.5), color: EditorialPalette.inkBody)
        lbl.widthAnchor.constraint(equalToConstant: width).isActive = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let row = NSStackView(views: [lbl, slider, valueLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    private func makeFlagInputRow(label: String, color: NSColor, field: NSTextField) -> NSView {
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = makeSymbolImage("flag.fill", pointSize: 10, weight: .semibold, color: color)
        let text = makeEditorialLabel(label, font: EditorialPalette.monoBadgeFont, color: color)
        let badge = NSStackView(views: [icon, text])
        badge.orientation = .horizontal
        badge.alignment = .centerY
        badge.spacing = 4
        badge.widthAnchor.constraint(equalToConstant: 60).isActive = true

        let row = NSStackView(views: [badge, field])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private static func makeTextField(placeholder: String) -> NSTextField {
        let field = NSTextField()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.isBordered = true
        field.bezelStyle = .squareBezel
        field.drawsBackground = true
        field.backgroundColor = EditorialPalette.paperPlate
        field.font = NSFont.systemFont(ofSize: 12.5)
        field.textColor = EditorialPalette.ink
        field.placeholderString = placeholder
        if #available(macOS 11.0, *) {
            field.contentType = nil
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    // MARK: - Actions & Load/Save

    @objc private func thresholdChanged() {
        let snapped = (thresholdSlider.doubleValue / 0.02).rounded() * 0.02
        thresholdSlider.doubleValue = snapped
        thresholdValueLabel.stringValue = String(format: "%.2f", snapped)
    }

    @objc private func silenceChanged() {
        let snapped = (silenceSlider.doubleValue / 0.5).rounded() * 0.5
        silenceSlider.doubleValue = snapped
        silenceValueLabel.stringValue = String(format: "%.1f s", snapped)
    }

    @objc private func opacityChanged() {
        let snapped = (opacitySlider.doubleValue / 0.05).rounded() * 0.05
        opacitySlider.doubleValue = snapped
        opacityValueLabel.stringValue = "\(Int((snapped * 100).rounded()))%"
    }

    private func loadFromConfiguration() {
        let cfg = viewModel.configuration
        p0Field.stringValue = cfg.p0Keywords.joined(separator: ", ")
        p1Field.stringValue = cfg.p1Keywords.joined(separator: ", ")
        p2Field.stringValue = cfg.p2Keywords.joined(separator: ", ")
        stopField.stringValue = cfg.stopKeywords.joined(separator: ", ")
        silenceSlider.doubleValue = cfg.silenceTimeoutSeconds
        silenceValueLabel.stringValue = String(format: "%.1f s", cfg.silenceTimeoutSeconds)
        timestampToggle.state = cfg.includeTimestamp ? .on : .off
        completionSoundToggle.state = cfg.playCompletionSound ? .on : .off
        onDeviceToggle.state = cfg.requireOnDeviceRecognition ? .on : .off
        alwaysOnTopToggle.state = cfg.alwaysOnTop ? .on : .off
        opacitySlider.doubleValue = cfg.windowOpacity
        opacityValueLabel.stringValue = "\(Int((cfg.windowOpacity * 100).rounded()))%"
        speakerToggle.state = (cfg.speakerVerificationEnabled && viewModel.voiceprintProfile != nil) ? .on : .off
        thresholdSlider.doubleValue = Double(cfg.speakerSimilarityThreshold)
        thresholdValueLabel.stringValue = String(format: "%.2f", cfg.speakerSimilarityThreshold)
        pathLabel.stringValue = cfg.markdownFilePath
    }

    private func saveAndClose() {
        var updated = viewModel.configuration
        let parsedP0 = AppConfiguration.parseKeywordList(from: p0Field.stringValue)
        let parsedP1 = AppConfiguration.parseKeywordList(from: p1Field.stringValue)
        let parsedP2 = AppConfiguration.parseKeywordList(from: p2Field.stringValue)
        let parsedStops = AppConfiguration.parseKeywordList(from: stopField.stringValue)

        if !(parsedP0 + parsedP1 + parsedP2).isEmpty {
            updated.p0Keywords = parsedP0
            updated.p1Keywords = parsedP1
            updated.p2Keywords = parsedP2
        }
        updated.stopKeywords = parsedStops
        updated.silenceTimeoutSeconds = silenceSlider.doubleValue
        updated.includeTimestamp = (timestampToggle.state == .on)
        updated.playCompletionSound = (completionSoundToggle.state == .on)
        updated.requireOnDeviceRecognition = (onDeviceToggle.state == .on)
        updated.alwaysOnTop = (alwaysOnTopToggle.state == .on)
        updated.windowOpacity = opacitySlider.doubleValue
        updated.speakerVerificationEnabled = (speakerToggle.state == .on) && (viewModel.voiceprintProfile != nil)
        updated.speakerSimilarityThreshold = Float(thresholdSlider.doubleValue)

        viewModel.applyConfiguration(updated, reloadMarkdown: false)
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if viewModel.isEnrollingVoiceprint {
            viewModel.cancelVoiceprintEnrollment()
        }
        viewModel.onEnrollmentChanged = nil
        onClosed()
    }
}
