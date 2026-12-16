import AppKit
import MeetingFocusTodoCore

// MARK: - Helpers

@MainActor
func editorialPriorityColor(_ priority: TodoPriority?) -> NSColor {
    switch priority {
    case .p0: return EditorialPalette.priorityP0
    case .p1: return EditorialPalette.priorityP1
    case .p2: return EditorialPalette.priorityP2
    case nil: return EditorialPalette.muted
    }
}

@MainActor
func editorialPriorityWash(_ priority: TodoPriority?) -> NSColor {
    switch priority {
    case .p0: return EditorialPalette.priorityP0Wash
    case .p1: return EditorialPalette.priorityP1Wash
    case .p2: return EditorialPalette.priorityP2Wash
    case nil: return EditorialPalette.paperWell
    }
}

@MainActor
func makeEditorialLabel(
    _ text: String,
    font: NSFont,
    color: NSColor,
    wraps: Bool = false,
    selectable: Bool = false
) -> NSTextField {
    let field = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    field.font = font
    field.textColor = color
    field.isEditable = false
    field.isSelectable = selectable
    field.drawsBackground = false
    field.isBezeled = false
    field.translatesAutoresizingMaskIntoConstraints = false
    return field
}

@MainActor
func makeSymbolImage(_ systemName: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    guard let base = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
        return nil
    }
    let tinted = NSImage(size: base.size, flipped: false) { rect in
        base.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    tinted.isTemplate = false
    return tinted
}

// MARK: - Editorial Rule

final class EditorialRuleView: NSView {
    init(color: NSColor = EditorialPalette.rule, height: CGFloat = EditorialPalette.ruleHairWidth) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    init(color: NSColor, width: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - Flipped Containers for Top-Aligned NSScrollView

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Zero-Allocation CALayer Waveform Bars

final class EditorialWaveBarsView: NSView {
    private let thresholds: [Float] = [0.06, 0.18, 0.36, 0.58]
    private var barLayers: [CALayer] = []
    private let tintColor: NSColor

    init(tint: NSColor = EditorialPalette.accentInk) {
        self.tintColor = tint
        super.init(frame: NSRect(x: 0, y: 0, width: 14, height: 10))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        for _ in 0..<4 {
            let bar = CALayer()
            bar.cornerRadius = 1
            bar.backgroundColor = tint.withAlphaComponent(0.42).cgColor
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 14),
            heightAnchor.constraint(equalToConstant: 10)
        ])
        updateLevel(0)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        updateLevel(lastLevel)
    }

    private var lastLevel: Float = 0

    func updateLevel(_ level: Float) {
        lastLevel = level
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let barW: CGFloat = 2
        let gap: CGFloat = 2
        for (idx, bar) in barLayers.enumerated() {
            let active = level >= thresholds[idx]
            let height: CGFloat = active ? CGFloat(5 + idx * 2) : 3
            let clampedH = min(height, 10)
            let x = CGFloat(idx) * (barW + gap)
            bar.frame = CGRect(x: x, y: 0, width: barW, height: clampedH)
            bar.backgroundColor = tintColor.withAlphaComponent(active ? 1.0 : 0.42).cgColor
        }
        CATransaction.commit()
    }
}

// MARK: - Hoverable Base Control

class HoverableControl: NSView {
    var onClick: (() -> Void)?
    private(set) var isHovering: Bool = false {
        didSet {
            if oldValue != isHovering { updateAppearance() }
        }
    }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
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
        isHovering = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
    }

    override func mouseDown(with event: NSEvent) {
        // Consume mouseDown so window background drag does not swallow clicks
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc) {
            onClick?()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    func updateAppearance() {}
}

// MARK: - Mode Tab Button (清单 / 原文)

final class EditorialModeTabButton: HoverableControl {
    private let label: NSTextField
    private let underline = NSView()

    var isSelected: Bool = false {
        didSet { updateAppearance() }
    }

    init(title: String) {
        self.label = makeEditorialLabel(title, font: EditorialPalette.tabFontRegular, color: EditorialPalette.muted)
        super.init(frame: .zero)

        underline.translatesAutoresizingMaskIntoConstraints = false
        underline.wantsLayer = true
        underline.layer?.backgroundColor = EditorialPalette.ink.cgColor

        addSubview(label)
        addSubview(underline)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),

            underline.leadingAnchor.constraint(equalTo: leadingAnchor),
            underline.trailingAnchor.constraint(equalTo: trailingAnchor),
            underline.bottomAnchor.constraint(equalTo: bottomAnchor),
            underline.heightAnchor.constraint(equalToConstant: 1.5)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateAppearance() {
        label.font = isSelected ? EditorialPalette.tabFontSelected : EditorialPalette.tabFontRegular
        label.textColor = isSelected
            ? EditorialPalette.ink
            : (isHovering ? EditorialPalette.inkBody : EditorialPalette.muted)
        underline.isHidden = !isSelected
    }
}

// MARK: - Listen Capsule Button (监听 / 停止)

final class EditorialListenCapsuleButton: HoverableControl {
    private let micImageView = NSImageView()
    private let waveBarsView = EditorialWaveBarsView(tint: EditorialPalette.accentInk)
    private let titleLabel = makeEditorialLabel("监听", font: EditorialPalette.controlFont, color: EditorialPalette.accentInk)
    private let stack = NSStackView()
    private var heightConstraint: NSLayoutConstraint!
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!

    var isListening: Bool = false {
        didSet { updateAppearance() }
    }

    var isCompact: Bool = false {
        didSet {
            if oldValue != isCompact {
                heightConstraint.constant = isCompact ? 26 : 28
                leadingConstraint.constant = isCompact ? 10 : 12
                trailingConstraint.constant = isCompact ? -10 : -12
                layer?.cornerRadius = isCompact ? 13 : 14
                titleLabel.font = NSFont.systemFont(ofSize: isCompact ? 11.5 : 12, weight: .medium)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 14
        toolTip = "开始/停止本地语音关键词监听 (⌘⇧L)"

        micImageView.translatesAutoresizingMaskIntoConstraints = false
        micImageView.image = makeSymbolImage("mic.fill", pointSize: 10.5, weight: .semibold, color: EditorialPalette.accentInk)
        micImageView.imageScaling = .scaleNone

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(micImageView)
        stack.addArrangedSubview(waveBarsView)
        stack.addArrangedSubview(titleLabel)
        addSubview(stack)

        heightConstraint = heightAnchor.constraint(equalToConstant: 28)
        leadingConstraint = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        trailingConstraint = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)

        NSLayoutConstraint.activate([
            heightConstraint,
            leadingConstraint,
            trailingConstraint,
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    func updateAudioLevel(_ level: Float) {
        guard isListening else { return }
        waveBarsView.updateLevel(level)
    }

    override func updateAppearance() {
        micImageView.isHidden = isListening
        waveBarsView.isHidden = !isListening
        titleLabel.stringValue = isListening ? "停止" : "监听"
        let base = isListening ? EditorialPalette.accent : EditorialPalette.ink
        let alpha: CGFloat = isHovering ? (isListening ? 0.88 : 0.84) : 1.0
        layer?.backgroundColor = base.withAlphaComponent(alpha).cgColor
        if !isListening {
            waveBarsView.updateLevel(0)
        }
    }
}

// MARK: - Ghost Icon Button (📌 / •••)

final class EditorialGhostIconButton: HoverableControl {
    private let imageView = NSImageView()
    private var symbolName: String
    private let pointSize: CGFloat
    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!

    var isActive: Bool = false {
        didSet { updateAppearance() }
    }

    var controlSize: CGFloat = 28 {
        didSet {
            if oldValue != controlSize {
                widthConstraint.constant = controlSize
                heightConstraint.constant = controlSize
                layer?.cornerRadius = controlSize <= 22 ? 4 : 6
            }
        }
    }

    init(symbolName: String, pointSize: CGFloat = 12.5, size: CGFloat = 28, helpText: String) {
        self.symbolName = symbolName
        self.pointSize = pointSize
        self.controlSize = size
        super.init(frame: .zero)
        layer?.cornerRadius = size <= 22 ? 4 : 6
        toolTip = helpText

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleNone
        addSubview(imageView)

        widthConstraint = widthAnchor.constraint(equalToConstant: size)
        heightConstraint = heightAnchor.constraint(equalToConstant: size)
        NSLayoutConstraint.activate([
            widthConstraint,
            heightConstraint,
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    func setSymbol(_ name: String, active: Bool, helpText: String) {
        self.symbolName = name
        self.isActive = active
        self.toolTip = helpText
        updateAppearance()
    }

    override func updateAppearance() {
        let color = isActive
            ? EditorialPalette.ink
            : (isHovering ? EditorialPalette.inkBody : EditorialPalette.muted)
        let weight: NSFont.Weight = isActive ? .semibold : .regular
        imageView.image = makeSymbolImage(symbolName, pointSize: pointSize, weight: weight, color: color)
        layer?.backgroundColor = isHovering ? EditorialPalette.paperWell.cgColor : NSColor.clear.cgColor
    }
}

// MARK: - Sharp Editorial Action Button (落笔 / 取消 / 完成)

final class EditorialActionButton: HoverableControl {
    enum Style {
        case solidInk
        case solidAccent
        case outlined
    }

    private let style: Style
    private let label: NSTextField

    init(title: String, style: Style, cornerRadius: CGFloat = 4, height: CGFloat = 24, horizontalPadding: CGFloat = 10) {
        self.style = style
        let textColor: NSColor = switch style {
        case .solidInk, .solidAccent: EditorialPalette.accentInk
        case .outlined: EditorialPalette.inkBody
        }
        let font: NSFont = switch style {
        case .solidInk, .solidAccent: EditorialPalette.captionMediumFont
        case .outlined: EditorialPalette.captionFont
        }
        self.label = makeEditorialLabel(title, font: font, color: textColor)
        super.init(frame: .zero)

        layer?.cornerRadius = cornerRadius
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalPadding),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalPadding),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    func setTitle(_ title: String) {
        label.stringValue = title
    }

    override func updateAppearance() {
        switch style {
        case .solidInk:
            layer?.backgroundColor = EditorialPalette.ink.withAlphaComponent(isHovering ? 0.85 : 1.0).cgColor
            layer?.borderWidth = 0
        case .solidAccent:
            layer?.backgroundColor = EditorialPalette.accent.withAlphaComponent(isHovering ? 0.88 : 1.0).cgColor
            layer?.borderWidth = 0
        case .outlined:
            layer?.backgroundColor = (isHovering ? EditorialPalette.paperWell : EditorialPalette.paperPlate).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = EditorialPalette.ruleStrong.cgColor
        }
    }
}

// MARK: - Square Editorial Checkbox

final class EditorialCheckboxButton: HoverableControl {
    private let box = NSView()
    private let checkImage = NSImageView()

    init(compact: Bool = false) {
        super.init(frame: .zero)
        toolTip = "勾选完成（完成后从本页隐藏，保留在「原文」中）"

        let boxSize: CGFloat = compact ? 14 : 16
        let hitSize: CGFloat = compact ? 18 : 22

        box.translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.cornerRadius = compact ? 2.5 : 3
        box.layer?.borderWidth = 1.25
        addSubview(box)

        checkImage.translatesAutoresizingMaskIntoConstraints = false
        checkImage.image = makeSymbolImage("checkmark", pointSize: compact ? 8 : 9, weight: .bold, color: EditorialPalette.muted)
        checkImage.imageScaling = .scaleNone
        box.addSubview(checkImage)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: hitSize),
            heightAnchor.constraint(equalToConstant: hitSize),
            box.centerXAnchor.constraint(equalTo: centerXAnchor),
            box.centerYAnchor.constraint(equalTo: centerYAnchor),
            box.widthAnchor.constraint(equalToConstant: boxSize),
            box.heightAnchor.constraint(equalToConstant: boxSize),
            checkImage.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            checkImage.centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateAppearance() {
        box.layer?.backgroundColor = (isHovering ? EditorialPalette.paperHover : EditorialPalette.paperPlate).cgColor
        box.layer?.borderColor = (isHovering ? EditorialPalette.ink : EditorialPalette.ruleStrong).cgColor
        checkImage.isHidden = !isHovering
    }
}

// MARK: - Priority Tag + Popover Picker (P0 / P1 / P2 with True Print Colors)

final class EditorialPriorityBadgeButton: HoverableControl {
    private let flagView = NSImageView()
    private let label: NSTextField
    private let stack = NSStackView()
    private let isCompact: Bool
    private var activePopover: NSPopover?

    var priority: TodoPriority? {
        didSet { updateAppearance() }
    }
    var onSelectPriority: ((TodoPriority) -> Void)?

    init(priority: TodoPriority?, helpText: String, interactive: Bool = true, compact: Bool = false) {
        self.priority = priority
        self.isCompact = compact
        let badgeFont = compact
            ? NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
            : EditorialPalette.monoBadgeFont
        self.label = makeEditorialLabel("P2", font: badgeFont, color: EditorialPalette.priorityP2)
        super.init(frame: .zero)
        layer?.cornerRadius = compact ? 3 : 4
        layer?.borderWidth = 1
        toolTip = helpText

        flagView.translatesAutoresizingMaskIntoConstraints = false
        flagView.imageScaling = .scaleNone
        flagView.setContentHuggingPriority(.required, for: .horizontal)
        flagView.setContentCompressionResistancePriority(.required, for: .horizontal)

        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = compact ? 3 : 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.required, for: .horizontal)
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(flagView)
        stack.addArrangedSubview(label)
        addSubview(stack)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        let hPad: CGFloat = compact ? 5 : 6
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: compact ? 18 : 20),
            widthAnchor.constraint(equalToConstant: compact ? 38 : 44),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: hPad),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -hPad)
        ])

        if interactive {
            onClick = { [weak self] in
                self?.togglePriorityPopover()
            }
        }

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateAppearance() {
        let color = editorialPriorityColor(priority)
        let wash = editorialPriorityWash(priority)
        flagView.image = makeSymbolImage("flag.fill", pointSize: isCompact ? 8.5 : 9.5, weight: .semibold, color: color)
        label.stringValue = priority?.label ?? "P-"
        label.textColor = color
        layer?.backgroundColor = wash.cgColor
        layer?.borderColor = color.withAlphaComponent(isHovering ? 0.50 : 0.28).cgColor
    }

    private func togglePriorityPopover() {
        if let pop = activePopover, pop.isShown {
            pop.close()
            activePopover = nil
            return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .aqua)

        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 112, height: 96))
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

        for candidate in TodoPriority.allCases {
            let row = EditorialPriorityMenuOptionRow(
                priority: candidate,
                isSelected: candidate == self.priority
            ) { [weak self, weak popover] in
                popover?.close()
                self?.activePopover = nil
                self?.priority = candidate
                self?.onSelectPriority?(candidate)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        vc.view = root
        popover.contentViewController = vc
        popover.contentSize = NSSize(width: 112, height: 96)
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        activePopover = popover
    }
}

private final class EditorialPriorityMenuOptionRow: HoverableControl {
    private let isSelected: Bool

    init(priority: TodoPriority, isSelected: Bool, onSelect: @escaping () -> Void) {
        self.isSelected = isSelected
        super.init(frame: .zero)
        self.onClick = onSelect
        layer?.cornerRadius = 4

        let color = editorialPriorityColor(priority)
        let flag = NSImageView()
        flag.translatesAutoresizingMaskIntoConstraints = false
        flag.image = makeSymbolImage("flag.fill", pointSize: 10.5, weight: .semibold, color: color)

        let text = makeEditorialLabel(priority.label, font: EditorialPalette.monoBadgeFont, color: color)

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false

        let check = NSImageView()
        check.translatesAutoresizingMaskIntoConstraints = false
        check.image = makeSymbolImage("checkmark", pointSize: 10, weight: .bold, color: EditorialPalette.ink)
        check.isHidden = !isSelected

        let hstack = NSStackView(views: [flag, text, spacer, check])
        hstack.orientation = .horizontal
        hstack.alignment = .centerY
        hstack.spacing = 7
        hstack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hstack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            hstack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            hstack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            hstack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateAppearance() {
        layer?.backgroundColor = (isHovering ? EditorialPalette.paperWell : NSColor.clear).cgColor
    }
}

// MARK: - Popover Menu Row

final class EditorialPopoverMenuRow: HoverableControl {
    private let iconView = NSImageView()
    private let symbolName: String

    init(title: String, symbolName: String, shortcut: String, action: @escaping () -> Void) {
        self.symbolName = symbolName
        super.init(frame: .zero)
        self.onClick = action
        layer?.cornerRadius = 4

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleNone

        let titleLabel = makeEditorialLabel(title, font: NSFont.systemFont(ofSize: 12.5), color: EditorialPalette.ink)
        let shortcutLabel = makeEditorialLabel(shortcut, font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), color: EditorialPalette.subtle)
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let hstack = NSStackView(views: [iconView, titleLabel, spacer, shortcutLabel])
        hstack.orientation = .horizontal
        hstack.alignment = .centerY
        hstack.spacing = 8
        hstack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hstack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            hstack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            hstack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            hstack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateAppearance() {
        let iconColor = isHovering ? EditorialPalette.ink : EditorialPalette.muted
        iconView.image = makeSymbolImage(symbolName, pointSize: 11.5, weight: .regular, color: iconColor)
        layer?.backgroundColor = (isHovering ? EditorialPalette.paperWell : NSColor.clear).cgColor
    }
}

// MARK: - Voice-Only Status Pill (只听我说)

final class EditorialVoiceOnlyPillButton: HoverableControl {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 4
        toolTip = "已开启个人声音过滤，他人与外放声音不会误触发（点击调整）"

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = makeSymbolImage("person.wave.2.fill", pointSize: 9.5, weight: .medium, color: EditorialPalette.accent)

        let label = makeEditorialLabel("只听我说", font: NSFont.systemFont(ofSize: 11, weight: .medium), color: EditorialPalette.accent)

        let stack = NSStackView(views: [icon, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateAppearance() {
        layer?.backgroundColor = EditorialPalette.accentTint.withAlphaComponent(isHovering ? 1.0 : 0.85).cgColor
    }
}
