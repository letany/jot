import AppKit
import Darwin
import MeetingFocusTodoCore

private final class NonTextRootView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class ClickToFocusTextField: NSTextField {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        refusesFirstResponder = false
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSTextFieldDelegate, NSTextViewDelegate, NSWindowDelegate {
    private static let standardMinSize = NSSize(width: 400, height: 420)
    private static let standardDefaultSize = NSSize(width: 460, height: 620)
    private static let compactMinSize = NSSize(width: 340, height: 120)
    private static let compactDefaultWidth: CGFloat = 384

    private let viewModel: MeetingTodoViewModel
    private let onOpenPreferences: () -> Void
    private let rootView = NonTextRootView()

    // Window geometry memory across mode switches
    private var savedStandardSize: NSSize = MainWindowController.standardDefaultSize
    private var savedCompactWidth: CGFloat = MainWindowController.compactDefaultWidth
    private var appliedCompactMode: Bool?
    private var isProgrammaticWindowResize: Bool = false

    // Header controls & responsive layout constraints
    private let wordmarkLabel = makeEditorialLabel("Jot", font: EditorialPalette.wordmarkFont, color: EditorialPalette.ink)
    private let countLabel = makeEditorialLabel("0 条待办", font: EditorialPalette.countFont, color: EditorialPalette.muted)
    private let tabsStack = NSStackView()
    private let checklistTab = EditorialModeTabButton(title: DocumentViewMode.checklist.rawValue)
    private let markdownTab = EditorialModeTabButton(title: DocumentViewMode.markdown.rawValue)
    private let listenButton = EditorialListenCapsuleButton(frame: .zero)
    private let compactModeButton = EditorialGhostIconButton(symbolName: "rectangle.compress.vertical", pointSize: 12, helpText: "切换精简模式（仅展示最新 2 条待办，⌘⇧M）")
    private let pinButton = EditorialGhostIconButton(symbolName: "pin", helpText: "置顶在所有应用前面")
    private let moreButton = EditorialGhostIconButton(symbolName: "ellipsis", helpText: "文档操作与偏好设置")
    private var morePopover: NSPopover?

    private var mastheadTopConstraint: NSLayoutConstraint!
    private var mastheadBottomConstraint: NSLayoutConstraint!
    private var mastheadLeadingConstraint: NSLayoutConstraint!
    private var mastheadTrailingConstraint: NSLayoutConstraint!
    private var heavyRuleLeadingConstraint: NSLayoutConstraint!
    private var heavyRuleTrailingConstraint: NSLayoutConstraint!
    private var checklistLeadingConstraint: NSLayoutConstraint!
    private var checklistTrailingConstraint: NSLayoutConstraint!

    // Conditional error banner
    private let errorBannerContainer = NSView()
    private let errorMessageLabel = makeEditorialLabel("", font: EditorialPalette.captionFont, color: EditorialPalette.ink, wraps: true, selectable: true)

    // Standard Live Capture Band
    private let captureBannerContainer = NSView()
    private let captureAccentBar = NSView()
    private let capturePriorityTag = EditorialPriorityBadgeButton(priority: .p0, helpText: "", interactive: false)
    private let captureHintLabel = makeEditorialLabel("", font: EditorialPalette.captionFont, color: EditorialPalette.muted)
    private let captureContentLabel = makeEditorialLabel("", font: EditorialPalette.bodyMediumFont, color: EditorialPalette.ink, wraps: true)

    // Compact Live Capture Strip ("当记录的时候，也可以小一点框框")
    private let compactCaptureContainer = NSView()
    private let compactCaptureAccentBar = NSView()
    private let compactCapturePriorityTag = EditorialPriorityBadgeButton(priority: .p0, helpText: "", interactive: false, compact: true)
    private let compactCaptureContentLabel = makeEditorialLabel("", font: NSFont.systemFont(ofSize: 12.5, weight: .medium), color: EditorialPalette.ink, wraps: true)

    // Body containers
    private let bodyContainer = NSView()
    private let checklistScrollView = NSScrollView()
    private let checklistDocumentView = FlippedView()
    private let checklistStack = NSStackView()

    private var markdownScrollView: NSScrollView?
    private var markdownTextView: NSTextView?
    private var isProgrammaticMarkdownUpdate = false

    // Standard Bottom Composer
    private let standardComposerContainer = NSView()
    private var manualTodoPriority: TodoPriority = .p2
    private let composerPriorityButton = EditorialPriorityBadgeButton(priority: .p2, helpText: "选择优先级（P0 / P1 / P2）")
    private let composerField = ClickToFocusTextField(frame: .zero)
    private let composerSubmitButton = EditorialActionButton(title: "落笔", style: .solidInk, cornerRadius: 4, height: 24, horizontalPadding: 10)
    private let noticeLabel = makeEditorialLabel("", font: EditorialPalette.captionMediumFont, color: EditorialPalette.accent)
    private let voiceOnlyPill = EditorialVoiceOnlyPillButton(frame: .zero)

    // Compact Footer Strip (shown only for temporary feedback notice or voice-only badge)
    private let compactFooterContainer = NSView()
    private let compactNoticeLabel = makeEditorialLabel("", font: EditorialPalette.captionMediumFont, color: EditorialPalette.accent)
    private let compactVoiceOnlyPill = EditorialVoiceOnlyPillButton(frame: .zero)

    private var lastRenderedBlockCount: Int = 0
    private var lastRenderedMarkdown: String = ""
    private var lastRenderedMode: DocumentViewMode?
    private var lastRenderedCompact: Bool?
    private var lastRenderedKeywordSignature: String = ""

    init(viewModel: MeetingTodoViewModel, onOpenPreferences: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onOpenPreferences = onOpenPreferences

        let initialSize = viewModel.isCompactMode
            ? NSSize(width: MainWindowController.compactDefaultWidth, height: 184)
            : MainWindowController.standardDefaultSize

        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = "Jot"
        window.minSize = viewModel.isCompactMode ? MainWindowController.compactMinSize : MainWindowController.standardMinSize
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = EditorialPalette.paper
        window.appearance = NSAppearance(named: .aqua)
        window.sharingType = .readOnly // Explicitly visible in Feishu screen sharing
        window.hidesOnDeactivate = false
        NSWindow.allowsAutomaticWindowTabbing = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .fullScreenNone]
        // Hide green zoom button to prevent macOS ThemeWidgetControlViewService (~9.3 MB XPC)
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.initialFirstResponder = rootView
        window.center()

        super.init(window: window)
        window.delegate = self

        setupUI()
        bindViewModel()
        syncAll()
    }

    required init?(coder: NSCoder) { nil }

    func showMainWindow() {
        window?.makeFirstResponder(rootView)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(rootView)
        if viewModel.isCompactMode {
            fitCompactWindowHeight(animated: false)
        }
    }

    // MARK: - Layout Construction

    private func setupUI() {
        guard let window else { return }
        let root = rootView
        root.translatesAutoresizingMaskIntoConstraints = false
        root.wantsLayer = true
        root.layer?.backgroundColor = EditorialPalette.paper.cgColor
        window.contentView = root

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 0
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])

        // 1. Editorial Masthead
        let masthead = buildMasthead()
        mainStack.addArrangedSubview(masthead)
        masthead.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // Heavy ink rule
        let ruleWrapper = NSView()
        ruleWrapper.translatesAutoresizingMaskIntoConstraints = false
        let heavyRule = EditorialRuleView(color: EditorialPalette.ink, height: EditorialPalette.ruleHeavyWidth)
        ruleWrapper.addSubview(heavyRule)
        heavyRuleLeadingConstraint = heavyRule.leadingAnchor.constraint(equalTo: ruleWrapper.leadingAnchor, constant: EditorialPalette.horizontalInset)
        heavyRuleTrailingConstraint = heavyRule.trailingAnchor.constraint(equalTo: ruleWrapper.trailingAnchor, constant: -EditorialPalette.horizontalInset)
        NSLayoutConstraint.activate([
            heavyRule.topAnchor.constraint(equalTo: ruleWrapper.topAnchor),
            heavyRule.bottomAnchor.constraint(equalTo: ruleWrapper.bottomAnchor),
            heavyRuleLeadingConstraint,
            heavyRuleTrailingConstraint
        ])
        mainStack.addArrangedSubview(ruleWrapper)
        ruleWrapper.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 2. Conditional Error Banner
        buildErrorBanner()
        errorBannerContainer.isHidden = true
        mainStack.addArrangedSubview(errorBannerContainer)
        errorBannerContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 3. Conditional Live Capture Bands (Standard & Compact)
        buildLiveCaptureBand()
        captureBannerContainer.isHidden = true
        mainStack.addArrangedSubview(captureBannerContainer)
        captureBannerContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        buildCompactLiveCaptureStrip()
        compactCaptureContainer.isHidden = true
        mainStack.addArrangedSubview(compactCaptureContainer)
        compactCaptureContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 4. Main Body (Checklist + Lazy Markdown Source)
        buildBodyContainer()
        mainStack.addArrangedSubview(bodyContainer)
        bodyContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        bodyContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        bodyContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        // 5a. Standard Bottom Composer Strip
        buildBottomComposer()
        mainStack.addArrangedSubview(standardComposerContainer)
        standardComposerContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 5b. Compact Footer Strip
        buildCompactFooter()
        compactFooterContainer.isHidden = true
        mainStack.addArrangedSubview(compactFooterContainer)
        compactFooterContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func buildMasthead() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let attrWordmark = NSAttributedString(
            string: "Jot",
            attributes: [
                .font: EditorialPalette.wordmarkFont,
                .foregroundColor: EditorialPalette.ink,
                .kern: -0.4
            ]
        )
        wordmarkLabel.attributedStringValue = attrWordmark
        wordmarkLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        let leftStack = NSStackView(views: [wordmarkLabel, countLabel])
        leftStack.orientation = .horizontal
        leftStack.alignment = .firstBaseline
        leftStack.spacing = 8
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        checklistTab.onClick = { [weak self] in self?.viewModel.setViewMode(.checklist) }
        markdownTab.onClick = { [weak self] in self?.viewModel.setViewMode(.markdown) }
        tabsStack.setViews([checklistTab, markdownTab], in: .leading)
        tabsStack.orientation = .horizontal
        tabsStack.alignment = .centerY
        tabsStack.spacing = 14
        tabsStack.translatesAutoresizingMaskIntoConstraints = false

        listenButton.onClick = { [weak self] in self?.viewModel.toggleListening() }
        compactModeButton.onClick = { [weak self] in self?.viewModel.toggleCompactMode() }
        pinButton.onClick = { [weak self] in self?.viewModel.toggleAlwaysOnTop() }
        moreButton.onClick = { [weak self] in self?.toggleMorePopover() }

        let rightControls = NSStackView(views: [listenButton, compactModeButton, pinButton, moreButton])
        rightControls.orientation = .horizontal
        rightControls.alignment = .centerY
        rightControls.spacing = 3
        rightControls.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [leftStack, spacer, tabsStack, rightControls])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        mastheadTopConstraint = row.topAnchor.constraint(equalTo: container.topAnchor, constant: 30)
        mastheadBottomConstraint = row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        mastheadLeadingConstraint = row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: EditorialPalette.horizontalInset)
        mastheadTrailingConstraint = row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -EditorialPalette.horizontalInset)

        NSLayoutConstraint.activate([
            mastheadTopConstraint,
            mastheadBottomConstraint,
            mastheadLeadingConstraint,
            mastheadTrailingConstraint
        ])

        return container
    }

    private func buildErrorBanner() {
        errorBannerContainer.translatesAutoresizingMaskIntoConstraints = false

        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.backgroundColor = EditorialPalette.dangerWash.cgColor
        errorBannerContainer.addSubview(box)

        let leftBar = EditorialRuleView(color: EditorialPalette.danger, width: 3)
        let dismissBtn = EditorialGhostIconButton(symbolName: "xmark", pointSize: 10, size: 24, helpText: "关闭提示")
        dismissBtn.onClick = { [weak self] in
            self?.viewModel.errorMessage = nil
        }

        let bottomRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)

        box.addSubview(leftBar)
        box.addSubview(errorMessageLabel)
        box.addSubview(dismissBtn)
        box.addSubview(bottomRule)

        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: errorBannerContainer.topAnchor, constant: 6),
            box.bottomAnchor.constraint(equalTo: errorBannerContainer.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: errorBannerContainer.leadingAnchor, constant: 16),
            box.trailingAnchor.constraint(equalTo: errorBannerContainer.trailingAnchor, constant: -16),

            leftBar.topAnchor.constraint(equalTo: box.topAnchor),
            leftBar.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            leftBar.leadingAnchor.constraint(equalTo: box.leadingAnchor),

            errorMessageLabel.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            errorMessageLabel.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
            errorMessageLabel.leadingAnchor.constraint(equalTo: leftBar.trailingAnchor, constant: 8),
            errorMessageLabel.trailingAnchor.constraint(equalTo: dismissBtn.leadingAnchor, constant: -6),

            dismissBtn.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            dismissBtn.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),

            bottomRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        ])
    }

    private func buildLiveCaptureBand() {
        captureBannerContainer.translatesAutoresizingMaskIntoConstraints = false

        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.backgroundColor = EditorialPalette.paperWell.cgColor
        captureBannerContainer.addSubview(box)

        captureAccentBar.translatesAutoresizingMaskIntoConstraints = false
        captureAccentBar.wantsLayer = true
        captureAccentBar.layer?.backgroundColor = EditorialPalette.priorityP0.cgColor

        let finishBtn = EditorialActionButton(title: "落笔", style: .solidInk, cornerRadius: 4, height: 22, horizontalPadding: 9)
        finishBtn.onClick = { [weak self] in self?.viewModel.finishCaptureNow() }

        let cancelBtn = EditorialActionButton(title: "取消", style: .outlined, cornerRadius: 4, height: 22, horizontalPadding: 8)
        cancelBtn.onClick = { [weak self] in self?.viewModel.cancelCaptureNow() }

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topRow = NSStackView(views: [capturePriorityTag, captureHintLabel, spacer, finishBtn, cancelBtn])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let contentStack = NSStackView(views: [topRow, captureContentLabel])
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let bottomRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)

        box.addSubview(captureAccentBar)
        box.addSubview(contentStack)
        box.addSubview(bottomRule)

        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: captureBannerContainer.topAnchor),
            box.bottomAnchor.constraint(equalTo: captureBannerContainer.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: captureBannerContainer.leadingAnchor, constant: EditorialPalette.horizontalInset),
            box.trailingAnchor.constraint(equalTo: captureBannerContainer.trailingAnchor, constant: -EditorialPalette.horizontalInset),

            captureAccentBar.topAnchor.constraint(equalTo: box.topAnchor),
            captureAccentBar.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            captureAccentBar.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            captureAccentBar.widthAnchor.constraint(equalToConstant: 3),

            contentStack.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            contentStack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
            contentStack.leadingAnchor.constraint(equalTo: captureAccentBar.trailingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            topRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            captureContentLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),

            bottomRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        ])
    }

    private func buildCompactLiveCaptureStrip() {
        compactCaptureContainer.translatesAutoresizingMaskIntoConstraints = false

        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.backgroundColor = EditorialPalette.paperWell.cgColor
        compactCaptureContainer.addSubview(box)

        compactCaptureAccentBar.translatesAutoresizingMaskIntoConstraints = false
        compactCaptureAccentBar.wantsLayer = true
        compactCaptureAccentBar.layer?.backgroundColor = EditorialPalette.priorityP0.cgColor

        compactCaptureContentLabel.maximumNumberOfLines = 2
        compactCaptureContentLabel.lineBreakMode = .byWordWrapping
        compactCaptureContentLabel.cell?.truncatesLastVisibleLine = true
        compactCaptureContentLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        compactCaptureContentLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let finishBtn = EditorialActionButton(title: "落笔", style: .solidInk, cornerRadius: 3, height: 20, horizontalPadding: 7)
        finishBtn.onClick = { [weak self] in self?.viewModel.finishCaptureNow() }

        let cancelBtn = EditorialGhostIconButton(symbolName: "xmark", pointSize: 9.5, size: 20, helpText: "取消本次记录")
        cancelBtn.onClick = { [weak self] in self?.viewModel.cancelCaptureNow() }

        let row = NSStackView(views: [compactCapturePriorityTag, compactCaptureContentLabel, finishBtn, cancelBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false

        let bottomRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)

        box.addSubview(compactCaptureAccentBar)
        box.addSubview(row)
        box.addSubview(bottomRule)

        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: compactCaptureContainer.topAnchor),
            box.bottomAnchor.constraint(equalTo: compactCaptureContainer.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: compactCaptureContainer.leadingAnchor, constant: 16),
            box.trailingAnchor.constraint(equalTo: compactCaptureContainer.trailingAnchor, constant: -16),

            compactCaptureAccentBar.topAnchor.constraint(equalTo: box.topAnchor),
            compactCaptureAccentBar.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            compactCaptureAccentBar.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            compactCaptureAccentBar.widthAnchor.constraint(equalToConstant: 3),

            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: compactCaptureAccentBar.trailingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),

            bottomRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        ])
    }

    private func buildBodyContainer() {
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        checklistScrollView.translatesAutoresizingMaskIntoConstraints = false
        checklistScrollView.drawsBackground = false
        checklistScrollView.borderType = .noBorder
        checklistScrollView.hasVerticalScroller = true
        checklistScrollView.hasHorizontalScroller = false
        checklistScrollView.autohidesScrollers = true

        checklistDocumentView.translatesAutoresizingMaskIntoConstraints = false
        checklistStack.orientation = .vertical
        checklistStack.alignment = .leading
        checklistStack.spacing = 0
        checklistStack.translatesAutoresizingMaskIntoConstraints = false
        checklistDocumentView.addSubview(checklistStack)
        checklistScrollView.documentView = checklistDocumentView

        checklistLeadingConstraint = checklistStack.leadingAnchor.constraint(equalTo: checklistDocumentView.leadingAnchor, constant: EditorialPalette.horizontalInset)
        checklistTrailingConstraint = checklistStack.trailingAnchor.constraint(equalTo: checklistDocumentView.trailingAnchor, constant: -EditorialPalette.horizontalInset)

        NSLayoutConstraint.activate([
            checklistDocumentView.leadingAnchor.constraint(equalTo: checklistScrollView.contentView.leadingAnchor),
            checklistDocumentView.trailingAnchor.constraint(equalTo: checklistScrollView.contentView.trailingAnchor),
            checklistDocumentView.topAnchor.constraint(equalTo: checklistScrollView.contentView.topAnchor),
            checklistStack.topAnchor.constraint(equalTo: checklistDocumentView.topAnchor, constant: 4),
            checklistStack.bottomAnchor.constraint(equalTo: checklistDocumentView.bottomAnchor, constant: -6),
            checklistLeadingConstraint,
            checklistTrailingConstraint
        ])

        bodyContainer.addSubview(checklistScrollView)

        NSLayoutConstraint.activate([
            checklistScrollView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            checklistScrollView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            checklistScrollView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            checklistScrollView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor)
        ])
    }

    private func ensureMarkdownEditorLoaded() -> NSTextView {
        if let existing = markdownTextView {
            return existing
        }

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = true
        scroll.backgroundColor = EditorialPalette.paper
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        let textView = NSTextView()
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 14, height: 10)
        textView.backgroundColor = EditorialPalette.paper
        textView.drawsBackground = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = EditorialPalette.monoEditorFont
        textView.textColor = EditorialPalette.ink
        textView.insertionPointColor = EditorialPalette.ink
        textView.delegate = self
        scroll.documentView = textView

        bodyContainer.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor)
        ])

        self.markdownScrollView = scroll
        self.markdownTextView = textView
        return textView
    }

    private func releaseMarkdownEditorIfLoaded() {
        guard let scroll = markdownScrollView else { return }
        markdownTextView?.delegate = nil
        scroll.removeFromSuperview()
        markdownTextView = nil
        markdownScrollView = nil
        malloc_zone_pressure_relief(nil, 0)
    }

    private func buildBottomComposer() {
        standardComposerContainer.translatesAutoresizingMaskIntoConstraints = false
        standardComposerContainer.wantsLayer = true
        standardComposerContainer.layer?.backgroundColor = EditorialPalette.paperWell.withAlphaComponent(0.65).cgColor

        let topRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)
        standardComposerContainer.addSubview(topRule)

        composerPriorityButton.onSelectPriority = { [weak self] selected in
            self?.manualTodoPriority = selected
        }

        composerField.translatesAutoresizingMaskIntoConstraints = false
        composerField.isBordered = false
        composerField.drawsBackground = false
        composerField.focusRingType = .none
        composerField.font = NSFont.systemFont(ofSize: 13)
        composerField.textColor = EditorialPalette.ink
        composerField.placeholderAttributedString = NSAttributedString(
            string: "记一条待办，回车落笔…",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: EditorialPalette.subtle
            ]
        )
        if #available(macOS 11.0, *) {
            composerField.contentType = nil
        }
        composerField.delegate = self
        composerField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        composerField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        composerSubmitButton.onClick = { [weak self] in self?.submitManualTodo() }
        voiceOnlyPill.onClick = { [weak self] in self?.onOpenPreferences() }

        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeLabel.maximumNumberOfLines = 1
        noticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [composerPriorityButton, composerField, composerSubmitButton, noticeLabel, voiceOnlyPill])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.translatesAutoresizingMaskIntoConstraints = false
        standardComposerContainer.addSubview(row)

        NSLayoutConstraint.activate([
            topRule.topAnchor.constraint(equalTo: standardComposerContainer.topAnchor),
            topRule.leadingAnchor.constraint(equalTo: standardComposerContainer.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: standardComposerContainer.trailingAnchor),

            row.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: standardComposerContainer.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: standardComposerContainer.leadingAnchor, constant: EditorialPalette.horizontalInset),
            row.trailingAnchor.constraint(equalTo: standardComposerContainer.trailingAnchor, constant: -EditorialPalette.horizontalInset)
        ])
    }

    private func buildCompactFooter() {
        compactFooterContainer.translatesAutoresizingMaskIntoConstraints = false
        compactFooterContainer.wantsLayer = true
        compactFooterContainer.layer?.backgroundColor = EditorialPalette.paperWell.withAlphaComponent(0.55).cgColor

        let topRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)
        compactFooterContainer.addSubview(topRule)

        compactNoticeLabel.lineBreakMode = .byTruncatingTail
        compactNoticeLabel.maximumNumberOfLines = 1
        compactNoticeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        compactVoiceOnlyPill.onClick = { [weak self] in
            self?.onOpenPreferences()
        }

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [compactNoticeLabel, spacer, compactVoiceOnlyPill])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        compactFooterContainer.addSubview(row)

        NSLayoutConstraint.activate([
            topRule.topAnchor.constraint(equalTo: compactFooterContainer.topAnchor),
            topRule.leadingAnchor.constraint(equalTo: compactFooterContainer.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: compactFooterContainer.trailingAnchor),

            row.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: compactFooterContainer.bottomAnchor, constant: -5),
            row.leadingAnchor.constraint(equalTo: compactFooterContainer.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: compactFooterContainer.trailingAnchor, constant: -16)
        ])
    }

    // MARK: - ViewModel Binding & Rendering

    private func bindViewModel() {
        viewModel.onStateChanged = { [weak self] in
            self?.syncAll()
        }
        viewModel.onAudioLevelChanged = { [weak self] level in
            self?.listenButton.updateAudioLevel(level)
        }
    }

    func syncAll() {
        let isCompact = viewModel.isCompactMode
        applyWindowProperties()
        syncHeader(isCompact: isCompact)
        syncBanners(isCompact: isCompact)
        syncBody(isCompact: isCompact)
        syncFooters(isCompact: isCompact)
        syncWindowModeGeometry(isCompact: isCompact)
    }

    private func applyWindowProperties() {
        guard let window else { return }
        let targetLevel: NSWindow.Level = viewModel.configuration.alwaysOnTop ? .floating : .normal
        if window.level != targetLevel {
            window.level = targetLevel
        }
        let targetAlpha = CGFloat(min(1.0, max(0.55, viewModel.configuration.windowOpacity)))
        if abs(window.alphaValue - targetAlpha) > 0.005 {
            window.alphaValue = targetAlpha
        }
    }

    private func syncHeader(isCompact: Bool) {
        let inset: CGFloat = isCompact ? 16 : EditorialPalette.horizontalInset
        mastheadTopConstraint.constant = isCompact ? 26 : 30
        mastheadBottomConstraint.constant = isCompact ? -8 : -12
        mastheadLeadingConstraint.constant = inset
        mastheadTrailingConstraint.constant = -inset
        heavyRuleLeadingConstraint.constant = inset
        heavyRuleTrailingConstraint.constant = -inset
        checklistLeadingConstraint.constant = inset
        checklistTrailingConstraint.constant = -inset

        let summary = viewModel.todoSummary
        if isCompact {
            let preview = viewModel.compactChecklistPreview
            countLabel.stringValue = preview.hiddenOpenCount > 0
                ? "最新 \(preview.items.count) / \(preview.totalOpenCount) 条"
                : "\(summary.open) 条待办"
        } else {
            countLabel.stringValue = "\(summary.open) 条待办"
        }

        tabsStack.isHidden = isCompact
        checklistTab.isSelected = (viewModel.viewMode == .checklist)
        markdownTab.isSelected = (viewModel.viewMode == .markdown)

        listenButton.isCompact = isCompact
        listenButton.isListening = viewModel.isListening

        let iconSize: CGFloat = isCompact ? 26 : 28
        compactModeButton.controlSize = iconSize
        pinButton.controlSize = iconSize
        moreButton.controlSize = iconSize

        compactModeButton.setSymbol(
            isCompact ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
            active: isCompact,
            helpText: isCompact ? "展开完整视图（⌘⇧M）" : "切换精简模式（仅展示最新 2 条待办，⌘⇧M）"
        )

        let pinned = viewModel.configuration.alwaysOnTop
        pinButton.setSymbol(
            pinned ? "pin.fill" : "pin",
            active: pinned,
            helpText: pinned ? "窗口已置顶（点击取消）" : "置顶在所有应用前面"
        )
    }

    private func syncBanners(isCompact: Bool) {
        if let err = viewModel.errorMessage, !err.isEmpty {
            errorMessageLabel.stringValue = err
            errorBannerContainer.isHidden = false
        } else {
            errorBannerContainer.isHidden = true
        }

        if case .capturing(let keyword, let liveContent) = viewModel.capturePhase,
           viewModel.isCaptureConfirmedByOwner {
            let priority = viewModel.configuration.priority(forTriggerKeyword: keyword)
            let accentColor = editorialPriorityColor(priority)

            if isCompact {
                captureBannerContainer.isHidden = true
                compactCaptureAccentBar.layer?.backgroundColor = accentColor.cgColor
                compactCapturePriorityTag.priority = priority
                compactCaptureContentLabel.stringValue = liveContent.isEmpty ? "正在听取…" : liveContent
                compactCaptureContentLabel.textColor = liveContent.isEmpty ? EditorialPalette.muted : EditorialPalette.ink
                compactCaptureContainer.isHidden = false
            } else {
                compactCaptureContainer.isHidden = true
                captureAccentBar.layer?.backgroundColor = accentColor.cgColor
                capturePriorityTag.priority = priority
                captureHintLabel.stringValue = "停顿 \(String(format: "%.1f", viewModel.configuration.silenceTimeoutSeconds)) 秒或说结束口令落笔"
                captureContentLabel.stringValue = liveContent.isEmpty ? "正在听取你的发言…" : liveContent
                captureContentLabel.textColor = liveContent.isEmpty ? EditorialPalette.muted : EditorialPalette.ink
                captureBannerContainer.isHidden = false
            }
        } else {
            captureBannerContainer.isHidden = true
            compactCaptureContainer.isHidden = true
        }
    }

    private func syncBody(isCompact: Bool) {
        let isChecklist = isCompact || (viewModel.viewMode == .checklist)
        checklistScrollView.isHidden = !isChecklist

        let keywordSig = (viewModel.configuration.p0Keywords + ["|"] + viewModel.configuration.p1Keywords + ["|"] + viewModel.configuration.p2Keywords).joined(separator: ",")

        if isChecklist {
            releaseMarkdownEditorIfLoaded()
            if lastRenderedMarkdown != viewModel.markdownText
                || lastRenderedMode != .checklist
                || lastRenderedCompact != isCompact
                || lastRenderedKeywordSignature != keywordSig {
                if isCompact {
                    rebuildCompactChecklistRows()
                } else {
                    rebuildChecklistRows()
                }
                lastRenderedMarkdown = viewModel.markdownText
                lastRenderedMode = .checklist
                lastRenderedCompact = isCompact
                lastRenderedKeywordSignature = keywordSig
            }
        } else {
            let textView = ensureMarkdownEditorLoaded()
            markdownScrollView?.isHidden = false
            if textView.string != viewModel.markdownText {
                isProgrammaticMarkdownUpdate = true
                textView.string = viewModel.markdownText
                isProgrammaticMarkdownUpdate = false
            }
            lastRenderedMode = .markdown
            lastRenderedCompact = false
        }
    }

    private func syncFooters(isCompact: Bool) {
        standardComposerContainer.isHidden = isCompact

        if isCompact {
            let noticeText = viewModel.showsNoticeInCompactMode ? viewModel.lastSavedNotice : nil
            let hasNotice = !(noticeText ?? "").isEmpty
            let showVoiceOnly = !hasNotice && viewModel.isSpeakerVerificationActive
            compactFooterContainer.isHidden = !(hasNotice || showVoiceOnly)

            if hasNotice, let notice = noticeText {
                compactNoticeLabel.stringValue = notice
                compactNoticeLabel.isHidden = false
                compactVoiceOnlyPill.isHidden = true
            } else {
                compactNoticeLabel.isHidden = true
                compactVoiceOnlyPill.isHidden = !showVoiceOnly
            }
        } else {
            compactFooterContainer.isHidden = true
            syncBottomComposerRightSlot()
        }
    }

    private func syncWindowModeGeometry(isCompact: Bool) {
        guard let window else { return }

        if appliedCompactMode == nil {
            appliedCompactMode = isCompact
            window.minSize = isCompact ? Self.compactMinSize : Self.standardMinSize
            if isCompact {
                fitCompactWindowHeight(animated: false)
            }
            return
        }

        if appliedCompactMode != isCompact {
            let oldFrame = window.frame
            appliedCompactMode = isCompact

            if isCompact {
                savedStandardSize = oldFrame.size
                window.minSize = Self.compactMinSize
                window.makeFirstResponder(rootView)
                fitCompactWindowHeight(targetWidth: savedCompactWidth, animated: true)
            } else {
                savedCompactWidth = max(Self.compactMinSize.width, oldFrame.width)
                window.minSize = Self.standardMinSize
                let targetSize = NSSize(
                    width: max(Self.standardMinSize.width, savedStandardSize.width),
                    height: max(Self.standardMinSize.height, savedStandardSize.height)
                )
                let newOrigin = NSPoint(x: oldFrame.minX, y: oldFrame.maxY - targetSize.height)
                setWindowFrameSafely(NSRect(origin: newOrigin, size: targetSize), animated: true)
            }
        } else if isCompact {
            // Resize non-blocking during live capture updates so MainActor never stalls on nested animation runloops
            fitCompactWindowHeight(animated: false)
        }
    }

    private func fitCompactWindowHeight(targetWidth: CGFloat? = nil, animated: Bool) {
        guard let window, viewModel.isCompactMode else { return }
        let oldFrame = window.frame
        let width = max(Self.compactMinSize.width, targetWidth ?? oldFrame.width)

        // Force layout at target width to measure exact compact content height
        if abs(oldFrame.width - width) > 0.5 {
            setWindowFrameSafely(NSRect(x: oldFrame.minX, y: oldFrame.minY, width: width, height: oldFrame.height), animated: false)
        }
        rootView.layoutSubtreeIfNeeded()
        checklistDocumentView.layoutSubtreeIfNeeded()

        var desiredHeight: CGFloat = 0
        if let mainStack = rootView.subviews.first as? NSStackView {
            for view in mainStack.arrangedSubviews where !view.isHidden {
                if view === bodyContainer {
                    let contentH = max(44, checklistDocumentView.fittingSize.height)
                    desiredHeight += min(168, contentH)
                } else {
                    desiredHeight += view.fittingSize.height
                }
            }
        }

        let clampedHeight = min(286, max(Self.compactMinSize.height, ceil(desiredHeight) + 2))
        if abs(window.frame.height - clampedHeight) > 1.5 || abs(window.frame.width - width) > 0.5 {
            let current = window.frame
            let newOrigin = NSPoint(x: current.minX, y: current.maxY - clampedHeight)
            setWindowFrameSafely(NSRect(origin: newOrigin, size: NSSize(width: width, height: clampedHeight)), animated: animated)
        }
    }

    private func setWindowFrameSafely(_ frame: NSRect, animated: Bool) {
        guard let window else { return }
        isProgrammaticWindowResize = true
        window.setFrame(frame, display: true, animate: animated)
        isProgrammaticWindowResize = false
    }

    // MARK: - Checklist Rendering (Compact & Standard)

    private func rebuildCompactChecklistRows() {
        for subview in checklistStack.arrangedSubviews {
            checklistStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        let preview = viewModel.compactChecklistPreview
        if preview.items.isEmpty {
            let emptyRow = buildCompactEmptyStateView()
            checklistStack.addArrangedSubview(emptyRow)
            emptyRow.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
        } else {
            for (index, item) in preview.items.enumerated() {
                let row = EditorialCompactTodoRowView(
                    item: item,
                    showBottomRule: index < preview.items.count - 1,
                    onToggle: { [weak self] in
                        self?.viewModel.toggleTodo(atLineIndex: item.lineIndex)
                    },
                    onSelectPriority: { [weak self] priority in
                        self?.viewModel.setTodoPriority(atLineIndex: item.lineIndex, priority: priority)
                    }
                )
                checklistStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
            }
        }
        lastRenderedBlockCount = preview.items.count
    }

    private func buildCompactEmptyStateView() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let text: String
        let iconName: String
        let iconColor: NSColor
        if viewModel.todoSummary.completed > 0 {
            text = "未完成待办已清空（已归档 \(viewModel.todoSummary.completed) 条）"
            iconName = "checkmark"
            iconColor = EditorialPalette.accent
        } else {
            text = "点击「监听」，说「特别关注」等口令自动记入"
            iconName = "mic"
            iconColor = EditorialPalette.muted
        }

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = makeSymbolImage(iconName, pointSize: 11, weight: .medium, color: iconColor)

        let label = makeEditorialLabel(text, font: EditorialPalette.captionFont, color: EditorialPalette.muted, wraps: true)

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2)
        ])
        return container
    }

    private func filteredLedgerBlocks() -> [MarkdownDocumentBlock] {
        viewModel.visibleChecklistBlocks.filter { block in
            switch block {
            case .blank:
                return false
            case .heading(_, let level, let text):
                let defaultHeading = MarkdownTodoDocument.defaultHeader.replacingOccurrences(of: "# ", with: "")
                if level == 1 && (text == defaultHeading || text == "Jot") {
                    return false
                }
                return true
            case .todo, .text:
                return true
            }
        }
    }

    private func rebuildChecklistRows() {
        for subview in checklistStack.arrangedSubviews {
            checklistStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        let blocks = filteredLedgerBlocks()
        let hasOpenTodos = blocks.contains {
            if case .todo = $0 { return true }
            return false
        }

        if blocks.isEmpty {
            let emptyView = buildEmptyStateView()
            checklistStack.addArrangedSubview(emptyView)
            emptyView.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
        } else {
            for (index, block) in blocks.enumerated() {
                let row = buildLedgerRow(block, showBottomRule: index < blocks.count - 1)
                checklistStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
            }

            if !hasOpenTodos && viewModel.todoSummary.completed > 0 {
                let notice = buildClearedNoticeView()
                checklistStack.addArrangedSubview(notice)
                notice.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
            }
        }

        let previousCount = lastRenderedBlockCount
        lastRenderedBlockCount = blocks.count
        if blocks.count > previousCount && blocks.count > 0 {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checklistDocumentView.layoutSubtreeIfNeeded()
                let maxY = max(0, self.checklistDocumentView.frame.height - self.checklistScrollView.contentView.bounds.height)
                self.checklistScrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
                self.checklistScrollView.reflectScrolledClipView(self.checklistScrollView.contentView)
            }
        }
    }

    private func buildLedgerRow(_ block: MarkdownDocumentBlock, showBottomRule: Bool) -> NSView {
        switch block {
        case .heading(_, let level, let text):
            let container = NSView()
            container.translatesAutoresizingMaskIntoConstraints = false
            let label = makeEditorialLabel(
                text,
                font: NSFont.systemFont(ofSize: level == 1 ? 16 : 13, weight: .semibold),
                color: EditorialPalette.ink,
                wraps: true,
                selectable: true
            )
            let rule = EditorialRuleView(color: EditorialPalette.ruleStrong, height: EditorialPalette.ruleHairWidth)
            container.addSubview(label)
            container.addSubview(rule)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                rule.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
                rule.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                rule.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                rule.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6)
            ])
            return container

        case .todo(let item):
            return EditorialTodoRowView(
                item: item,
                showBottomRule: showBottomRule,
                onToggle: { [weak self] in
                    self?.viewModel.toggleTodo(atLineIndex: item.lineIndex)
                },
                onSelectPriority: { [weak self] priority in
                    self?.viewModel.setTodoPriority(atLineIndex: item.lineIndex, priority: priority)
                }
            )

        case .text(_, let text):
            let container = NSView()
            container.translatesAutoresizingMaskIntoConstraints = false
            let label = makeEditorialLabel(text, font: NSFont.systemFont(ofSize: 13), color: EditorialPalette.muted, wraps: true, selectable: true)
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
                label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
            return container

        case .blank:
            return NSView()
        }
    }

    private func buildEmptyStateView() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 56, left: 0, bottom: 24, right: 0)

        if viewModel.todoSummary.completed > 0 {
            let accentBar = EditorialRuleView(color: EditorialPalette.accent, width: 3)
            accentBar.heightAnchor.constraint(equalToConstant: 18).isActive = true
            let title = makeEditorialLabel("未完成待办已清空", font: NSFont.systemFont(ofSize: 15, weight: .semibold), color: EditorialPalette.ink)
            let h = NSStackView(views: [accentBar, title])
            h.orientation = .horizontal
            h.alignment = .centerY
            h.spacing = 8

            let subtitle = makeEditorialLabel(
                "已归档 \(viewModel.todoSummary.completed) 条完成事项，可在右上角切换「原文」查看完整记录。",
                font: EditorialPalette.captionFont,
                color: EditorialPalette.muted,
                wraps: true
            )
            stack.addArrangedSubview(h)
            stack.addArrangedSubview(subtitle)
            subtitle.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            let title = makeEditorialLabel("等待记录会议重点", font: NSFont.systemFont(ofSize: 15, weight: .semibold), color: EditorialPalette.ink)
            let subtitle = makeEditorialLabel(
                "点击右上角「监听」，说出以下任一口令即可自动记入清单：",
                font: EditorialPalette.captionFont,
                color: EditorialPalette.muted,
                wraps: true
            )
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(subtitle)
            subtitle.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let table = NSStackView()
            table.orientation = .vertical
            table.alignment = .leading
            table.spacing = 0
            table.translatesAutoresizingMaskIntoConstraints = false

            let topRule = EditorialRuleView(color: EditorialPalette.ruleStrong, height: 1)
            table.addArrangedSubview(topRule)
            topRule.widthAnchor.constraint(equalTo: table.widthAnchor).isActive = true

            for (priority, keywords) in [
                (TodoPriority.p0, viewModel.configuration.p0Keywords),
                (TodoPriority.p1, viewModel.configuration.p1Keywords),
                (TodoPriority.p2, viewModel.configuration.p2Keywords)
            ] where !keywords.isEmpty {
                let row = buildCueRow(priority: priority, keywords: keywords)
                table.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: table.widthAnchor).isActive = true
            }

            stack.addArrangedSubview(table)
            table.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        return stack
    }

    private func buildCueRow(priority: TodoPriority, keywords: [String]) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let badge = EditorialPriorityBadgeButton(priority: priority, helpText: "", interactive: false)
        let kwLabel = makeEditorialLabel(keywords.joined(separator: "、"), font: NSFont.systemFont(ofSize: 12.5), color: EditorialPalette.inkBody, wraps: true)
        let rule = EditorialRuleView(color: EditorialPalette.rule, height: 1)

        container.addSubview(badge)
        container.addSubview(kwLabel)
        container.addSubview(rule)

        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            badge.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),

            kwLabel.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
            kwLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            kwLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
            kwLabel.bottomAnchor.constraint(equalTo: rule.topAnchor, constant: -9),

            rule.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    private func buildClearedNoticeView() -> NSView {
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = makeSymbolImage("checkmark", pointSize: 11, weight: .bold, color: EditorialPalette.accent)

        let label = makeEditorialLabel(
            "未完成待办已清空，已完成 \(viewModel.todoSummary.completed) 条可在「原文」查看",
            font: EditorialPalette.captionFont,
            color: EditorialPalette.muted,
            wraps: true
        )

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 18, left: 0, bottom: 18, right: 0)
        return row
    }

    private func syncBottomComposerRightSlot() {
        let hasDraft = !composerField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasDraft {
            composerSubmitButton.isHidden = false
            noticeLabel.isHidden = true
            voiceOnlyPill.isHidden = true
        } else if let notice = viewModel.lastSavedNotice, !notice.isEmpty {
            composerSubmitButton.isHidden = true
            noticeLabel.stringValue = notice
            noticeLabel.isHidden = false
            voiceOnlyPill.isHidden = true
        } else if viewModel.isSpeakerVerificationActive {
            composerSubmitButton.isHidden = true
            noticeLabel.isHidden = true
            voiceOnlyPill.isHidden = false
        } else {
            composerSubmitButton.isHidden = true
            noticeLabel.isHidden = true
            voiceOnlyPill.isHidden = true
        }
    }

    // MARK: - More Popover

    private func toggleMorePopover() {
        if let existing = morePopover, existing.isShown {
            existing.close()
            morePopover = nil
            moreButton.isActive = false
            return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .aqua)

        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 234))
        root.wantsLayer = true
        root.layer?.backgroundColor = EditorialPalette.paperPlate.cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6)
        ])

        // File header
        let fileIcon = NSImageView()
        fileIcon.translatesAutoresizingMaskIntoConstraints = false
        fileIcon.image = makeSymbolImage("doc.text", pointSize: 10.5, weight: .regular, color: EditorialPalette.muted)
        let fileNameLabel = makeEditorialLabel(viewModel.markdownFileName, font: EditorialPalette.monoSmallFont, color: EditorialPalette.muted)
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        let fileRow = NSStackView(views: [fileIcon, fileNameLabel])
        fileRow.orientation = .horizontal
        fileRow.alignment = .centerY
        fileRow.spacing = 6
        fileRow.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        stack.addArrangedSubview(fileRow)
        fileRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let rule1 = EditorialRuleView(color: EditorialPalette.rule, height: 1)
        stack.addArrangedSubview(rule1)
        rule1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let closeMenu: () -> Void = { [weak self, weak popover] in
            popover?.close()
            self?.morePopover = nil
            self?.moreButton.isActive = false
        }

        let compactTitle = viewModel.isCompactMode ? "展开完整视图" : "切换精简模式"
        let compactIcon = viewModel.isCompactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical"

        let rows: [(String, String, String, () -> Void)] = [
            (compactTitle, compactIcon, "⇧⌘M", { [weak self] in closeMenu(); self?.viewModel.toggleCompactMode() }),
            ("复制全部内容", "doc.on.doc", "⇧⌘C", { [weak self] in closeMenu(); self?.viewModel.copyMarkdownToClipboard() }),
            ("新建本次会议文档", "doc.badge.plus", "⇧⌘N", { [weak self] in closeMenu(); self?.viewModel.createNewMeetingDocument() }),
            ("在 Finder 中显示", "folder", "⇧⌘O", { [weak self] in closeMenu(); self?.viewModel.revealMarkdownInFinder() }),
            ("从文件重新加载", "arrow.clockwise", "⇧⌘R", { [weak self] in closeMenu(); self?.viewModel.loadMarkdownFromDisk() })
        ]
        for (title, icon, shortcut, action) in rows {
            let r = EditorialPopoverMenuRow(title: title, symbolName: icon, shortcut: shortcut, action: action)
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let rule2 = EditorialRuleView(color: EditorialPalette.rule, height: 1)
        stack.addArrangedSubview(rule2)
        rule2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let prefsRow = EditorialPopoverMenuRow(title: "偏好设置…", symbolName: "slider.horizontal.3", shortcut: "⌘,") { [weak self] in
            closeMenu()
            self?.onOpenPreferences()
        }
        stack.addArrangedSubview(prefsRow)
        prefsRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        vc.view = root
        popover.contentViewController = vc
        popover.contentSize = NSSize(width: 224, height: 234)
        popover.show(relativeTo: moreButton.bounds, of: moreButton, preferredEdge: .maxY)
        morePopover = popover
        moreButton.isActive = true
    }

    // MARK: - Composer & Text Delegates

    private func submitManualTodo() {
        let text = composerField.stringValue
        composerField.stringValue = ""
        viewModel.addManualTodo(text, priority: manualTodoPriority)
        syncBottomComposerRightSlot()
        composerField.refusesFirstResponder = true
        window?.makeFirstResponder(rootView)
    }

    func controlTextDidChange(_ obj: Notification) {
        syncBottomComposerRightSlot()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        composerField.refusesFirstResponder = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submitManualTodo()
            return true
        }
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard !isProgrammaticMarkdownUpdate, let textView = markdownTextView else { return }
        viewModel.handleManualMarkdownEdit(textView.string)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticWindowResize, let window else { return }
        if viewModel.isCompactMode {
            savedCompactWidth = max(Self.compactMinSize.width, window.frame.width)
        } else {
            savedStandardSize = window.frame.size
        }
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.stopListening()
    }
}

// MARK: - Compact Editorial Todo Row View (Single-Line-First Top-2 Ledger)

private final class EditorialCompactTodoRowView: NSView {
    private let hoverBackground = NSView()
    private var trackingArea: NSTrackingArea?

    init(
        item: MarkdownTodoItem,
        showBottomRule: Bool,
        onToggle: @escaping () -> Void,
        onSelectPriority: @escaping (TodoPriority) -> Void
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        hoverBackground.translatesAutoresizingMaskIntoConstraints = false
        hoverBackground.wantsLayer = true
        hoverBackground.layer?.cornerRadius = 4
        hoverBackground.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hoverBackground)

        let checkbox = EditorialCheckboxButton(compact: true)
        checkbox.onClick = onToggle

        let priorityBadge = EditorialPriorityBadgeButton(
            priority: item.priority,
            helpText: "点击切换优先级（P0 / P1 / P2）",
            interactive: true,
            compact: true
        )
        priorityBadge.onSelectPriority = onSelectPriority
        priorityBadge.setContentHuggingPriority(.required, for: .horizontal)
        priorityBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 2.0
        paragraphStyle.lineBreakMode = .byWordWrapping
        let textLabel = makeEditorialLabel("", font: NSFont.systemFont(ofSize: 13), color: EditorialPalette.ink, wraps: true, selectable: true)
        textLabel.maximumNumberOfLines = 2
        textLabel.lineBreakMode = .byWordWrapping
        textLabel.cell?.truncatesLastVisibleLine = true
        textLabel.toolTip = item.displayText
        textLabel.attributedStringValue = NSAttributedString(
            string: item.displayText,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: EditorialPalette.ink,
                .paragraphStyle: paragraphStyle
            ]
        )
        textLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        hoverBackground.addSubview(checkbox)
        hoverBackground.addSubview(priorityBadge)
        hoverBackground.addSubview(textLabel)

        var trailingTextAnchor = hoverBackground.trailingAnchor
        var trailingConstant: CGFloat = -4

        if let ts = item.timestampText {
            let tsLabel = makeEditorialLabel(ts, font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), color: EditorialPalette.muted)
            tsLabel.setContentHuggingPriority(.required, for: .horizontal)
            tsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            hoverBackground.addSubview(tsLabel)
            NSLayoutConstraint.activate([
                tsLabel.topAnchor.constraint(equalTo: hoverBackground.topAnchor, constant: 10),
                tsLabel.trailingAnchor.constraint(equalTo: hoverBackground.trailingAnchor, constant: -4)
            ])
            trailingTextAnchor = tsLabel.leadingAnchor
            trailingConstant = -8
        }

        NSLayoutConstraint.activate([
            hoverBackground.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            hoverBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
            hoverBackground.trailingAnchor.constraint(equalTo: trailingAnchor),

            checkbox.topAnchor.constraint(equalTo: hoverBackground.topAnchor, constant: 8),
            checkbox.leadingAnchor.constraint(equalTo: hoverBackground.leadingAnchor, constant: 2),

            priorityBadge.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            priorityBadge.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 6),

            textLabel.topAnchor.constraint(equalTo: hoverBackground.topAnchor, constant: 8),
            textLabel.bottomAnchor.constraint(equalTo: hoverBackground.bottomAnchor, constant: -8),
            textLabel.leadingAnchor.constraint(equalTo: priorityBadge.trailingAnchor, constant: 8),
            textLabel.trailingAnchor.constraint(equalTo: trailingTextAnchor, constant: trailingConstant)
        ])

        if showBottomRule {
            let bottomRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)
            addSubview(bottomRule)
            NSLayoutConstraint.activate([
                bottomRule.topAnchor.constraint(equalTo: hoverBackground.bottomAnchor, constant: 1),
                bottomRule.leadingAnchor.constraint(equalTo: leadingAnchor),
                bottomRule.trailingAnchor.constraint(equalTo: trailingAnchor),
                bottomRule.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            hoverBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1).isActive = true
        }
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hoverBackground.layer?.backgroundColor = EditorialPalette.paperWell.withAlphaComponent(0.6).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        hoverBackground.layer?.backgroundColor = NSColor.clear.cgColor
    }
}

// MARK: - Standard Editorial Todo Row View

private final class EditorialTodoRowView: NSView {
    private let hoverBackground = NSView()
    private var trackingArea: NSTrackingArea?

    init(
        item: MarkdownTodoItem,
        showBottomRule: Bool,
        onToggle: @escaping () -> Void,
        onSelectPriority: @escaping (TodoPriority) -> Void
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        hoverBackground.translatesAutoresizingMaskIntoConstraints = false
        hoverBackground.wantsLayer = true
        hoverBackground.layer?.cornerRadius = 4
        hoverBackground.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hoverBackground)

        let checkbox = EditorialCheckboxButton(compact: false)
        checkbox.onClick = onToggle

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 3.5
        let textLabel = makeEditorialLabel("", font: EditorialPalette.bodyFont, color: EditorialPalette.ink, wraps: true, selectable: true)
        textLabel.attributedStringValue = NSAttributedString(
            string: item.displayText,
            attributes: [
                .font: EditorialPalette.bodyFont,
                .foregroundColor: EditorialPalette.ink,
                .paragraphStyle: paragraphStyle
            ]
        )

        let priorityBadge = EditorialPriorityBadgeButton(
            priority: item.priority,
            helpText: "点击切换优先级（P0 / P1 / P2）",
            interactive: true
        )
        priorityBadge.onSelectPriority = onSelectPriority

        var metaViews: [NSView] = [priorityBadge]
        if let ts = item.timestampText {
            let tsLabel = makeEditorialLabel(ts, font: EditorialPalette.monoSmallFont, color: EditorialPalette.muted)
            metaViews.append(tsLabel)
        }
        let metaSpacer = NSView()
        metaSpacer.translatesAutoresizingMaskIntoConstraints = false
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metaViews.append(metaSpacer)

        let metaRow = NSStackView(views: metaViews)
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 10
        metaRow.translatesAutoresizingMaskIntoConstraints = false

        let contentCol = NSStackView(views: [textLabel, metaRow])
        contentCol.orientation = .vertical
        contentCol.alignment = .leading
        contentCol.spacing = 7
        contentCol.translatesAutoresizingMaskIntoConstraints = false

        hoverBackground.addSubview(checkbox)
        hoverBackground.addSubview(contentCol)

        NSLayoutConstraint.activate([
            hoverBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            hoverBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
            hoverBackground.trailingAnchor.constraint(equalTo: trailingAnchor),

            checkbox.topAnchor.constraint(equalTo: hoverBackground.topAnchor, constant: 11),
            checkbox.leadingAnchor.constraint(equalTo: hoverBackground.leadingAnchor, constant: 4),

            contentCol.topAnchor.constraint(equalTo: hoverBackground.topAnchor, constant: 11),
            contentCol.bottomAnchor.constraint(equalTo: hoverBackground.bottomAnchor, constant: -11),
            contentCol.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 12),
            contentCol.trailingAnchor.constraint(equalTo: hoverBackground.trailingAnchor, constant: -4),
            textLabel.widthAnchor.constraint(equalTo: contentCol.widthAnchor),
            metaRow.widthAnchor.constraint(equalTo: contentCol.widthAnchor)
        ])

        if showBottomRule {
            let bottomRule = EditorialRuleView(color: EditorialPalette.rule, height: EditorialPalette.ruleHairWidth)
            addSubview(bottomRule)
            NSLayoutConstraint.activate([
                bottomRule.topAnchor.constraint(equalTo: hoverBackground.bottomAnchor, constant: 2),
                bottomRule.leadingAnchor.constraint(equalTo: leadingAnchor),
                bottomRule.trailingAnchor.constraint(equalTo: trailingAnchor),
                bottomRule.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            hoverBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2).isActive = true
        }
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hoverBackground.layer?.backgroundColor = EditorialPalette.paperWell.withAlphaComponent(0.6).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        hoverBackground.layer?.backgroundColor = NSColor.clear.cgColor
    }
}
