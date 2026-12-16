import Foundation

public struct MarkdownTodoItem: Identifiable, Equatable, Sendable {
    public let lineIndex: Int
    public let isCompleted: Bool
    public let text: String
    public let timestampText: String?
    public let priority: TodoPriority?
    public let displayText: String
    public let rawLine: String

    public var id: Int { lineIndex }

    public init(
        lineIndex: Int,
        isCompleted: Bool,
        text: String,
        timestampText: String? = nil,
        priority: TodoPriority? = nil,
        displayText: String? = nil,
        rawLine: String
    ) {
        self.lineIndex = lineIndex
        self.isCompleted = isCompleted
        self.text = text
        self.timestampText = timestampText
        self.priority = priority
        self.displayText = displayText ?? text
        self.rawLine = rawLine
    }
}

public enum MarkdownDocumentBlock: Identifiable, Equatable, Sendable {
    case heading(lineIndex: Int, level: Int, text: String)
    case todo(MarkdownTodoItem)
    case text(lineIndex: Int, text: String)
    case blank(lineIndex: Int)

    public var id: Int {
        switch self {
        case .heading(let lineIndex, _, _),
             .text(let lineIndex, _),
             .blank(let lineIndex):
            return lineIndex
        case .todo(let item):
            return item.lineIndex
        }
    }
}

public struct CompactChecklistPreview: Equatable, Sendable {
    public let items: [MarkdownTodoItem]
    public let totalOpenCount: Int

    public var hiddenOpenCount: Int {
        max(0, totalOpenCount - items.count)
    }

    public init(items: [MarkdownTodoItem], totalOpenCount: Int) {
        self.items = items
        self.totalOpenCount = totalOpenCount
    }
}

public enum MarkdownTodoDocument {
    public static let defaultHeader = "# 会议关注待办"

    public static func formatTodoLine(
        content: String,
        priority: TodoPriority?,
        timestamp: Date,
        includeTimestamp: Bool,
        timeZone: TimeZone = .current
    ) -> String {
        var parts: [String] = []

        if includeTimestamp {
            parts.append("[\(formatHourMinuteSecond(timestamp, timeZone: timeZone))]")
        }

        if let priority {
            parts.append("[\(priority.label)]")
        }

        let cleanedContent = content
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        parts.append(cleanedContent)
        return "- [ ] " + parts.joined(separator: " ")
    }

    public static func appendTodo(
        to markdown: String,
        content: String,
        priority: TodoPriority?,
        timestamp: Date,
        includeTimestamp: Bool = true,
        timeZone: TimeZone = .current
    ) -> String {
        let cleanedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedContent.isEmpty else { return markdown }

        let todoLine = formatTodoLine(
            content: cleanedContent,
            priority: priority,
            timestamp: timestamp,
            includeTimestamp: includeTimestamp,
            timeZone: timeZone
        )

        if markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(defaultHeader)\n\n\(todoLine)\n"
        }

        let normalized = markdown.hasSuffix("\n") ? markdown : markdown + "\n"
        return normalized + todoLine + "\n"
    }

    public static func parseBlocks(from markdown: String) -> [MarkdownDocumentBlock] {
        let lines = splitLinesPreservingStructure(markdown)
        return lines.enumerated().map { index, line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                return .blank(lineIndex: index)
            }

            if let todoItem = parseTodoLine(line, lineIndex: index) {
                return .todo(todoItem)
            }

            if let heading = parseHeading(trimmed, lineIndex: index) {
                return heading
            }

            return .text(lineIndex: index, text: line)
        }
    }

    /// Returns blocks for the Checklist view, excluding completed todo items.
    public static func parseVisibleChecklistBlocks(from markdown: String) -> [MarkdownDocumentBlock] {
        parseBlocks(from: markdown).filter { block in
            if case .todo(let item) = block {
                return !item.isCompleted
            }
            return true
        }
    }

    public static func parseTodoItems(from markdown: String) -> [MarkdownTodoItem] {
        parseBlocks(from: markdown).compactMap { block in
            if case .todo(let item) = block {
                return item
            }
            return nil
        }
    }

    /// Extracts at most `limit` latest open (unchecked) todo items in document order for compact mode.
    public static func compactChecklistPreview(
        from markdown: String,
        limit: Int = 2
    ) -> CompactChecklistPreview {
        let openItems = parseTodoItems(from: markdown).filter { !$0.isCompleted }
        let clampedLimit = max(0, limit)
        return CompactChecklistPreview(
            items: Array(openItems.suffix(clampedLimit)),
            totalOpenCount: openItems.count
        )
    }

    public static func toggleTodo(in markdown: String, atLineIndex lineIndex: Int) -> String {
        var lines = splitLinesPreservingStructure(markdown)
        guard lineIndex >= 0, lineIndex < lines.count else { return markdown }

        let line = lines[lineIndex]
        guard let toggledLine = toggledTodoLine(line) else { return markdown }
        lines[lineIndex] = toggledLine

        let hadTrailingNewline = markdown.hasSuffix("\n")
        let joined = lines.joined(separator: "\n")
        return hadTrailingNewline ? joined + "\n" : joined
    }

    public static func setTodoPriority(
        in markdown: String,
        atLineIndex lineIndex: Int,
        priority: TodoPriority
    ) -> String {
        var lines = splitLinesPreservingStructure(markdown)
        guard lineIndex >= 0, lineIndex < lines.count else { return markdown }

        let line = lines[lineIndex]
        guard let updatedLine = rewriteTodoPriorityLine(line, priority: priority) else {
            return markdown
        }
        lines[lineIndex] = updatedLine

        let hadTrailingNewline = markdown.hasSuffix("\n")
        let joined = lines.joined(separator: "\n")
        return hadTrailingNewline ? joined + "\n" : joined
    }

    // MARK: - Private Helpers

    private static func formatHourMinuteSecond(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let second = calendar.component(.second, from: date)
        return String(format: "%02d:%02d:%02d", hour, minute, second)
    }

    private static func splitLinesPreservingStructure(_ markdown: String) -> [String] {
        guard !markdown.isEmpty else { return [] }
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }

    private static func parseTodoLine(_ line: String, lineIndex: Int) -> MarkdownTodoItem? {
        guard let prefix = parseTodoPrefix(line) else { return nil }
        let text = String(prefix.remainder).trimmingCharacters(in: .whitespaces)
        let metadata = parseTodoMetadata(from: text)

        return MarkdownTodoItem(
            lineIndex: lineIndex,
            isCompleted: prefix.isCompleted,
            text: text,
            timestampText: metadata.timestampText,
            priority: metadata.priority,
            displayText: metadata.displayText,
            rawLine: line
        )
    }

    private struct TodoLinePrefix {
        let leadingSpaces: Substring
        let bullet: Substring
        let stateChar: Character
        let isCompleted: Bool
        let remainder: Substring
    }

    private static func parseTodoPrefix(_ line: String) -> TodoLinePrefix? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = line.dropFirst(leadingSpaces.count)

        guard rest.hasPrefix("- [") || rest.hasPrefix("* [") else { return nil }
        let bullet = rest.prefix(1)
        let afterMarker = rest.dropFirst(3)
        guard afterMarker.count >= 2 else { return nil }

        let stateChar = afterMarker[afterMarker.startIndex]
        let bracketIndex = afterMarker.index(after: afterMarker.startIndex)
        guard afterMarker[bracketIndex] == "]" else { return nil }

        let isCompleted: Bool
        switch stateChar {
        case " ":
            isCompleted = false
        case "x", "X":
            isCompleted = true
        default:
            return nil
        }

        let remainder = afterMarker[afterMarker.index(after: bracketIndex)...]
        return TodoLinePrefix(
            leadingSpaces: leadingSpaces,
            bullet: bullet,
            stateChar: stateChar,
            isCompleted: isCompleted,
            remainder: remainder
        )
    }

    private static func parseTodoMetadata(
        from text: String
    ) -> (timestampText: String?, priority: TodoPriority?, displayText: String) {
        var remaining = text[...]
        var timestampText: String?
        var priority: TodoPriority?

        if let bracketToken = consumeLeadingBracketToken(from: remaining),
           isTimestampToken(bracketToken.content) {
            timestampText = bracketToken.content
            remaining = bracketToken.after.drop(while: { $0 == " " || $0 == "\t" })
        }

        if let bracketToken = consumeLeadingBracketToken(from: remaining),
           let parsedPriority = TodoPriority(tag: bracketToken.content) {
            priority = parsedPriority
            remaining = bracketToken.after.drop(while: { $0 == " " || $0 == "\t" })
        }

        return (timestampText, priority, String(remaining).trimmingCharacters(in: .whitespaces))
    }

    private static func consumeLeadingBracketToken(
        from slice: Substring
    ) -> (content: String, after: Substring)? {
        guard slice.first == "[" else { return nil }
        let afterOpen = slice.index(after: slice.startIndex)
        guard let closeIndex = slice[afterOpen...].firstIndex(of: "]") else { return nil }
        let content = String(slice[afterOpen..<closeIndex])
        let after = slice[slice.index(after: closeIndex)...]
        return (content, after)
    }

    private static func isTimestampToken(_ token: String) -> Bool {
        let parts = token.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return false }
        return parts.allSatisfy { part in
            part.count == 2 && part.allSatisfy(\.isNumber)
        }
    }

    private static func toggledTodoLine(_ line: String) -> String? {
        guard let prefix = parseTodoPrefix(line) else { return nil }
        let nextState = prefix.isCompleted ? " " : "x"
        return "\(prefix.leadingSpaces)\(prefix.bullet) [\(nextState)]\(prefix.remainder)"
    }

    private static func rewriteTodoPriorityLine(_ line: String, priority: TodoPriority) -> String? {
        guard let prefix = parseTodoPrefix(line) else { return nil }
        let text = String(prefix.remainder).trimmingCharacters(in: .whitespaces)
        let metadata = parseTodoMetadata(from: text)

        var parts: [String] = []
        if let timestamp = metadata.timestampText {
            parts.append("[\(timestamp)]")
        }
        parts.append("[\(priority.label)]")
        if !metadata.displayText.isEmpty {
            parts.append(metadata.displayText)
        }

        return "\(prefix.leadingSpaces)\(prefix.bullet) [\(prefix.stateChar)] " + parts.joined(separator: " ")
    }

    private static func parseHeading(_ trimmedLine: String, lineIndex: Int) -> MarkdownDocumentBlock? {
        let hashes = trimmedLine.prefix(while: { $0 == "#" })
        guard !hashes.isEmpty, hashes.count <= 6 else { return nil }
        let remainder = trimmedLine.dropFirst(hashes.count)
        guard remainder.first == " " else { return nil }
        let text = remainder.trimmingCharacters(in: .whitespaces)
        return .heading(lineIndex: lineIndex, level: hashes.count, text: text)
    }
}
