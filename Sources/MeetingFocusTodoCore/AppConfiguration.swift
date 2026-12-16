import Foundation

public enum TodoPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case p0 = "P0"
    case p1 = "P1"
    case p2 = "P2"

    public var id: String { rawValue }

    public var label: String { rawValue }

    public var sortRank: Int {
        switch self {
        case .p0: return 0
        case .p1: return 1
        case .p2: return 2
        }
    }

    public init?(tag: String) {
        switch tag.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "P0": self = .p0
        case "P1": self = .p1
        case "P2": self = .p2
        default: return nil
        }
    }
}

public struct AppConfiguration: Codable, Equatable, Sendable {
    public var p0Keywords: [String]
    public var p1Keywords: [String]
    public var p2Keywords: [String]
    public var stopKeywords: [String]
    public var silenceTimeoutSeconds: TimeInterval
    public var localeIdentifier: String
    public var requireOnDeviceRecognition: Bool
    public var markdownFilePath: String
    public var includeTimestamp: Bool
    public var windowOpacity: Double
    public var alwaysOnTop: Bool
    public var compactMode: Bool
    public var speakerVerificationEnabled: Bool
    public var speakerSimilarityThreshold: Float
    public var playCompletionSound: Bool

    public var triggerKeywords: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for kw in p0Keywords + p1Keywords + p2Keywords {
            let trimmed = kw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed.lowercased()) else { continue }
            seen.insert(trimmed.lowercased())
            result.append(trimmed)
        }
        return result
    }

    public init(
        p0Keywords: [String] = ["特别关注", "重点关注"],
        p1Keywords: [String] = ["需要关注"],
        p2Keywords: [String] = ["记一下"],
        stopKeywords: [String] = ["记录结束", "结束记录", "好了"],
        silenceTimeoutSeconds: TimeInterval = 2.5,
        localeIdentifier: String = "zh-CN",
        requireOnDeviceRecognition: Bool = true,
        markdownFilePath: String = AppConfiguration.defaultMarkdownFilePath(),
        includeTimestamp: Bool = true,
        windowOpacity: Double = 0.96,
        alwaysOnTop: Bool = true,
        compactMode: Bool = false,
        speakerVerificationEnabled: Bool = false,
        speakerSimilarityThreshold: Float = 0.38,
        playCompletionSound: Bool = true
    ) {
        self.p0Keywords = p0Keywords
        self.p1Keywords = p1Keywords
        self.p2Keywords = p2Keywords
        self.stopKeywords = stopKeywords
        self.silenceTimeoutSeconds = silenceTimeoutSeconds
        self.localeIdentifier = localeIdentifier
        self.requireOnDeviceRecognition = requireOnDeviceRecognition
        self.markdownFilePath = markdownFilePath
        self.includeTimestamp = includeTimestamp
        self.windowOpacity = windowOpacity
        self.alwaysOnTop = alwaysOnTop
        self.compactMode = compactMode
        self.speakerVerificationEnabled = speakerVerificationEnabled
        self.speakerSimilarityThreshold = speakerSimilarityThreshold
        self.playCompletionSound = playCompletionSound
    }

    public func priority(forTriggerKeyword keyword: String) -> TodoPriority {
        let normalized = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if p0Keywords.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized }) {
            return .p0
        }
        if p1Keywords.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized }) {
            return .p1
        }
        return .p2
    }

    // Backwards-compatible Codable so legacy config.json with `triggerKeywords` loads cleanly.
    private enum CodingKeys: String, CodingKey {
        case p0Keywords
        case p1Keywords
        case p2Keywords
        case triggerKeywords
        case stopKeywords
        case silenceTimeoutSeconds
        case localeIdentifier
        case requireOnDeviceRecognition
        case markdownFilePath
        case includeTimestamp
        case windowOpacity
        case alwaysOnTop
        case compactMode
        case speakerVerificationEnabled
        case speakerSimilarityThreshold
        case playCompletionSound
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppConfiguration()

        if container.contains(.p0Keywords) || container.contains(.p1Keywords) || container.contains(.p2Keywords) {
            self.p0Keywords = try container.decodeIfPresent([String].self, forKey: .p0Keywords) ?? defaults.p0Keywords
            self.p1Keywords = try container.decodeIfPresent([String].self, forKey: .p1Keywords) ?? defaults.p1Keywords
            self.p2Keywords = try container.decodeIfPresent([String].self, forKey: .p2Keywords) ?? defaults.p2Keywords
        } else if let legacyTriggers = try container.decodeIfPresent([String].self, forKey: .triggerKeywords) {
            var p0: [String] = []
            var p1: [String] = []
            var p2: [String] = []
            for kw in legacyTriggers {
                if kw.contains("特别") || kw.contains("重点") {
                    p0.append(kw)
                } else if kw.contains("需要") {
                    p1.append(kw)
                } else {
                    p2.append(kw)
                }
            }
            self.p0Keywords = p0
            self.p1Keywords = p1
            self.p2Keywords = p2
        } else {
            self.p0Keywords = defaults.p0Keywords
            self.p1Keywords = defaults.p1Keywords
            self.p2Keywords = defaults.p2Keywords
        }

        self.stopKeywords = try container.decodeIfPresent([String].self, forKey: .stopKeywords) ?? defaults.stopKeywords
        self.silenceTimeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .silenceTimeoutSeconds) ?? defaults.silenceTimeoutSeconds
        self.localeIdentifier = try container.decodeIfPresent(String.self, forKey: .localeIdentifier) ?? defaults.localeIdentifier
        self.requireOnDeviceRecognition = try container.decodeIfPresent(Bool.self, forKey: .requireOnDeviceRecognition) ?? defaults.requireOnDeviceRecognition
        self.markdownFilePath = try container.decodeIfPresent(String.self, forKey: .markdownFilePath) ?? defaults.markdownFilePath
        self.includeTimestamp = try container.decodeIfPresent(Bool.self, forKey: .includeTimestamp) ?? defaults.includeTimestamp
        self.windowOpacity = try container.decodeIfPresent(Double.self, forKey: .windowOpacity) ?? defaults.windowOpacity
        self.alwaysOnTop = try container.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? defaults.alwaysOnTop
        self.compactMode = try container.decodeIfPresent(Bool.self, forKey: .compactMode) ?? defaults.compactMode
        self.speakerVerificationEnabled = try container.decodeIfPresent(Bool.self, forKey: .speakerVerificationEnabled) ?? defaults.speakerVerificationEnabled
        self.speakerSimilarityThreshold = try container.decodeIfPresent(Float.self, forKey: .speakerSimilarityThreshold) ?? defaults.speakerSimilarityThreshold
        self.playCompletionSound = try container.decodeIfPresent(Bool.self, forKey: .playCompletionSound) ?? defaults.playCompletionSound
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(p0Keywords, forKey: .p0Keywords)
        try container.encode(p1Keywords, forKey: .p1Keywords)
        try container.encode(p2Keywords, forKey: .p2Keywords)
        try container.encode(stopKeywords, forKey: .stopKeywords)
        try container.encode(silenceTimeoutSeconds, forKey: .silenceTimeoutSeconds)
        try container.encode(localeIdentifier, forKey: .localeIdentifier)
        try container.encode(requireOnDeviceRecognition, forKey: .requireOnDeviceRecognition)
        try container.encode(markdownFilePath, forKey: .markdownFilePath)
        try container.encode(includeTimestamp, forKey: .includeTimestamp)
        try container.encode(windowOpacity, forKey: .windowOpacity)
        try container.encode(alwaysOnTop, forKey: .alwaysOnTop)
        try container.encode(compactMode, forKey: .compactMode)
        try container.encode(speakerVerificationEnabled, forKey: .speakerVerificationEnabled)
        try container.encode(speakerSimilarityThreshold, forKey: .speakerSimilarityThreshold)
        try container.encode(playCompletionSound, forKey: .playCompletionSound)
    }

    public static func defaultMarkdownFilePath(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        homeDirectory
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("MeetingFocusTodo", isDirectory: true)
            .appendingPathComponent("todos.md")
            .path
    }

    public static func parseKeywordList(from rawText: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n\r")
        var seen = Set<String>()
        var result: [String] = []
        for piece in rawText.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        return result
    }
}
