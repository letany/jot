import AppKit

// Hallmark · shape: app screen · genre: editorial · theme: Editorial (Pure AppKit)
// Warm uncoated cotton paper (#F7F5F0), printed charcoal ink (#1A1B1E), heavy 2.5pt + 1px rules,
// restrained printer's forest green (#1F6E48), and muted print-ink priority pigments.

@MainActor
enum EditorialPalette {
    // MARK: - Surface Ladder
    static let paper = NSColor(srgbRed: 0.969, green: 0.961, blue: 0.941, alpha: 1.0)      // #F7F5F0
    static let paperWell = NSColor(srgbRed: 0.937, green: 0.929, blue: 0.902, alpha: 1.0)  // #EFEDE6
    static let paperHover = NSColor(srgbRed: 0.906, green: 0.894, blue: 0.859, alpha: 1.0) // #E7E4DB
    static let paperPlate = NSColor(srgbRed: 0.988, green: 0.984, blue: 0.973, alpha: 1.0) // #FCFBF8

    // MARK: - Ink Ladder
    static let ink = NSColor(srgbRed: 0.102, green: 0.106, blue: 0.118, alpha: 1.0)        // #1A1B1E
    static let inkBody = NSColor(srgbRed: 0.208, green: 0.212, blue: 0.227, alpha: 1.0)    // #35363A
    static let muted = NSColor(srgbRed: 0.459, green: 0.443, blue: 0.416, alpha: 1.0)      // #75716A
    static let subtle = NSColor(srgbRed: 0.616, green: 0.596, blue: 0.557, alpha: 1.0)     // #9D988E

    // MARK: - Rules
    static let rule = NSColor(srgbRed: 0.839, green: 0.824, blue: 0.788, alpha: 1.0)       // #D6D2C9
    static let ruleStrong = NSColor(srgbRed: 0.647, green: 0.627, blue: 0.584, alpha: 1.0) // #A5A095
    static let ruleHeavyWidth: CGFloat = 2.5
    static let ruleHairWidth: CGFloat = 1.0

    // MARK: - Signal Accent (Printer's Forest Green)
    static let accent = NSColor(srgbRed: 0.122, green: 0.431, blue: 0.282, alpha: 1.0)     // #1F6E48
    static let accentInk = NSColor(srgbRed: 0.980, green: 0.976, blue: 0.961, alpha: 1.0)  // #FAF9F5
    static let accentTint = NSColor(srgbRed: 0.906, green: 0.945, blue: 0.922, alpha: 1.0) // #E7F1EB

    // MARK: - Editorial Priority Pigments
    static let priorityP0 = NSColor(srgbRed: 0.722, green: 0.196, blue: 0.153, alpha: 1.0)     // #B83227
    static let priorityP0Wash = NSColor(srgbRed: 0.965, green: 0.914, blue: 0.906, alpha: 1.0) // #F6E9E7
    static let priorityP1 = NSColor(srgbRed: 0.710, green: 0.396, blue: 0.114, alpha: 1.0)     // #B5651D
    static let priorityP1Wash = NSColor(srgbRed: 0.965, green: 0.933, blue: 0.894, alpha: 1.0) // #F6EEE4
    static let priorityP2 = NSColor(srgbRed: 0.180, green: 0.353, blue: 0.494, alpha: 1.0)     // #2E5A7E
    static let priorityP2Wash = NSColor(srgbRed: 0.906, green: 0.933, blue: 0.953, alpha: 1.0) // #E7EEF3

    static let danger = NSColor(srgbRed: 0.722, green: 0.196, blue: 0.153, alpha: 1.0)
    static let dangerWash = NSColor(srgbRed: 0.965, green: 0.914, blue: 0.906, alpha: 1.0)

    // MARK: - Spacing & Geometry
    static let horizontalInset: CGFloat = 20
    static let radiusSharp: CGFloat = 2

    // MARK: - Typography
    static let wordmarkFont: NSFont = {
        if let descriptor = NSFont.systemFont(ofSize: 18, weight: .bold).fontDescriptor.withDesign(.serif),
           let font = NSFont(descriptor: descriptor, size: 18) {
            return font
        }
        return NSFont(name: "Georgia-Bold", size: 18) ?? NSFont.boldSystemFont(ofSize: 18)
    }()

    static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    static let sectionHeadFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let bodyFont = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let bodyMediumFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    static let controlFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let tabFontRegular = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let tabFontSelected = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let captionFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let captionMediumFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let monoSmallFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    static let monoBadgeFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    static let monoEditorFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
}
