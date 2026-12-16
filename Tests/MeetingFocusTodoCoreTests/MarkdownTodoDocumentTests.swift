import Foundation
import Testing
@testable import MeetingFocusTodoCore

@Suite("MarkdownTodoDocument & Storage Tests")
struct MarkdownTodoDocumentTests {
    private let fixedDate: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 15
        components.hour = 16
        components.minute = 32
        components.second = 9
        components.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    private let shanghaiTZ = TimeZone(secondsFromGMT: 8 * 3600)!

    @Test("Formats todo line with HH:mm:ss timestamp and P0/P1/P2 priority without trigger keyword tag")
    func formatsTodoLine() {
        let full = MarkdownTodoDocument.formatTodoLine(
            content: "下周三前确认接口",
            priority: .p0,
            timestamp: fixedDate,
            includeTimestamp: true,
            timeZone: shanghaiTZ
        )
        #expect(full == "- [ ] [16:32:09] [P0] 下周三前确认接口")

        let noTimestamp = MarkdownTodoDocument.formatTodoLine(
            content: "下周三前确认接口",
            priority: .p1,
            timestamp: fixedDate,
            includeTimestamp: false,
            timeZone: shanghaiTZ
        )
        #expect(noTimestamp == "- [ ] [P1] 下周三前确认接口")

        let noPriority = MarkdownTodoDocument.formatTodoLine(
            content: "下周三前确认接口",
            priority: nil,
            timestamp: fixedDate,
            includeTimestamp: true,
            timeZone: shanghaiTZ
        )
        #expect(noPriority == "- [ ] [16:32:09] 下周三前确认接口")
    }

    @Test("Appends first todo with default header when document is empty")
    func appendsToEmptyMarkdown() {
        let result = MarkdownTodoDocument.appendTodo(
            to: "",
            content: "核对回滚预案",
            priority: .p1,
            timestamp: fixedDate,
            includeTimestamp: true,
            timeZone: shanghaiTZ
        )

        #expect(result == "# 会议关注待办\n\n- [ ] [16:32:09] [P1] 核对回滚预案\n")
    }

    @Test("Appends todo preserving existing notes and formatting")
    func appendsToExistingMarkdown() {
        let existing = "# 产品评审\n\n参会人：张三、李四\n- [x] 确认交互稿\n"
        let result = MarkdownTodoDocument.appendTodo(
            to: existing,
            content: "补充灰度方案",
            priority: .p0,
            timestamp: fixedDate,
            includeTimestamp: true,
            timeZone: shanghaiTZ
        )

        #expect(
            result == "# 产品评审\n\n参会人：张三、李四\n- [x] 确认交互稿\n- [ ] [16:32:09] [P0] 补充灰度方案\n"
        )
    }

    @Test("Parses timestamp, priority, display text, and toggles exact todo line")
    func parsesAndTogglesTodo() {
        let doc = """
        # 会议关注待办

        背景说明
        - [ ] [16:32:09] [P0] 第一条待办
        - [x] [16:33:15] [P2] 第二条已完成
        * [X] 第三条大写勾选
        - [ ] [16:57] [特别关注] 旧格式兼容条目
        """

        let items = MarkdownTodoDocument.parseTodoItems(from: doc)
        #expect(items.count == 4)
        #expect(items[0].lineIndex == 3)
        #expect(items[0].isCompleted == false)
        #expect(items[0].timestampText == "16:32:09")
        #expect(items[0].priority == .p0)
        #expect(items[0].displayText == "第一条待办")

        #expect(items[1].isCompleted == true)
        #expect(items[1].timestampText == "16:33:15")
        #expect(items[1].priority == .p2)
        #expect(items[1].displayText == "第二条已完成")

        #expect(items[2].isCompleted == true)
        #expect(items[2].priority == nil)
        #expect(items[2].displayText == "第三条大写勾选")

        #expect(items[3].timestampText == "16:57")
        #expect(items[3].priority == nil)
        #expect(items[3].displayText == "[特别关注] 旧格式兼容条目")

        let toggled = MarkdownTodoDocument.toggleTodo(in: doc, atLineIndex: 3)
        let toggledItems = MarkdownTodoDocument.parseTodoItems(from: toggled)
        #expect(toggledItems[0].isCompleted == true)

        let toggledBack = MarkdownTodoDocument.toggleTodo(in: toggled, atLineIndex: 3)
        #expect(toggledBack == doc)
    }

    @Test("Updates or inserts priority on a specific todo line without altering other fields")
    func updatesTodoPriority() {
        let doc = """
        # 会议关注待办

        - [ ] [16:32:09] [P2] 需要升级优先级
        - [ ] [16:33:00] 原本没有优先级
        - [ ] 既无时间也无优先级
        """

        let step1 = MarkdownTodoDocument.setTodoPriority(in: doc, atLineIndex: 2, priority: .p0)
        #expect(step1.contains("- [ ] [16:32:09] [P0] 需要升级优先级"))

        let step2 = MarkdownTodoDocument.setTodoPriority(in: step1, atLineIndex: 3, priority: .p1)
        #expect(step2.contains("- [ ] [16:33:00] [P1] 原本没有优先级"))

        let step3 = MarkdownTodoDocument.setTodoPriority(in: step2, atLineIndex: 4, priority: .p2)
        #expect(step3.contains("- [ ] [P2] 既无时间也无优先级"))
    }

    @Test("Filters out completed todo items for checklist display while keeping headings and open items")
    func filtersOutCompletedItems() {
        let doc = """
        # 会议关注待办

        - [x] [16:30:00] [P0] 已完成项
        - [ ] [16:32:09] [P1] 未完成项一
        * [X] 另一条已完成
        - [ ] [16:35:00] [P2] 未完成项二
        """

        let visible = MarkdownTodoDocument.parseVisibleChecklistBlocks(from: doc)
        let visibleTodos = visible.compactMap { block -> MarkdownTodoItem? in
            if case .todo(let item) = block { return item }
            return nil
        }

        #expect(visibleTodos.count == 2)
        #expect(visibleTodos.map(\.displayText) == ["未完成项一", "未完成项二"])
        #expect(visible.contains(where: { if case .heading = $0 { return true }; return false }))
    }

    @Test("Extracts latest-N open todos for compact mode and counts hidden open items")
    func compactChecklistPreviewLimitsToLatestTwoOpenItems() {
        let doc = """
        # 会议关注待办

        - [x] [16:30:00] [P0] 已完成项应忽略
        - [ ] [16:32:09] [P0] 第一条未完成
        - [ ] [16:33:10] [P1] 第二条未完成
        - [ ] [16:34:11] [P2] 第三条未完成
        - [ ] [16:35:12] [P0] 第四条未完成
        """

        let preview = MarkdownTodoDocument.compactChecklistPreview(from: doc, limit: 2)
        #expect(preview.items.map(\.displayText) == ["第三条未完成", "第四条未完成"])
        #expect(preview.totalOpenCount == 4)
        #expect(preview.hiddenOpenCount == 2)

        // Completing the latest item pulls the next most recent open item into view
        let toggledLatest = MarkdownTodoDocument.toggleTodo(in: doc, atLineIndex: preview.items[1].lineIndex)
        let afterToggle = MarkdownTodoDocument.compactChecklistPreview(from: toggledLatest, limit: 2)
        #expect(afterToggle.items.map(\.displayText) == ["第二条未完成", "第三条未完成"])
        #expect(afterToggle.totalOpenCount == 3)
        #expect(afterToggle.hiddenOpenCount == 1)
    }

    @Test("AppConfiguration persists compactMode and defaults to false for legacy configs")
    func compactModeConfigurationPersistence() throws {
        var config = AppConfiguration()
        #expect(config.compactMode == false)

        config.compactMode = true
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppConfiguration.self, from: encoded)
        #expect(decoded.compactMode == true)

        let legacyJSON = #"{"alwaysOnTop": true}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppConfiguration.self, from: legacyJSON)
        #expect(decodedLegacy.compactMode == false)
    }

    @Test("AppConfiguration persists playCompletionSound and defaults to true for legacy configs")
    func completionSoundConfigurationPersistence() throws {
        var config = AppConfiguration()
        #expect(config.playCompletionSound == true)

        config.playCompletionSound = false
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppConfiguration.self, from: encoded)
        #expect(decoded.playCompletionSound == false)

        let legacyJSON = #"{"alwaysOnTop": true}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppConfiguration.self, from: legacyJSON)
        #expect(decodedLegacy.playCompletionSound == true)
    }

    @Test("Maps trigger keywords to P0/P1/P2 priorities and migrates legacy config")
    func mapsKeywordsToPriorityAndMigratesLegacyConfig() throws {
        let config = AppConfiguration()
        #expect(config.priority(forTriggerKeyword: "特别关注") == .p0)
        #expect(config.priority(forTriggerKeyword: "重点关注") == .p0)
        #expect(config.priority(forTriggerKeyword: "需要关注") == .p1)
        #expect(config.priority(forTriggerKeyword: "记一下") == .p2)

        let legacyJSON = """
        {
          "triggerKeywords": ["特别关注", "需要关注", "记一下"],
          "stopKeywords": ["好了"],
          "silenceTimeoutSeconds": 2.5
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AppConfiguration.self, from: legacyJSON)
        #expect(decoded.p0Keywords == ["特别关注"])
        #expect(decoded.p1Keywords == ["需要关注"])
        #expect(decoded.p2Keywords == ["记一下"])
    }

    @Test("LocalMarkdownFileStore creates parent directories and round-trips UTF-8 content")
    func localMarkdownFileStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingFocusTodoTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let filePath = tempDir.appendingPathComponent("nested/todos.md").path
        let store = LocalMarkdownFileStore()

        #expect(try store.load(from: filePath) == "")

        let content = "# 会议关注待办\n\n- [ ] 测试中文落盘\n"
        try store.save(content, to: filePath)
        #expect(try store.load(from: filePath) == content)
    }

    @Test("ConfigurationStore persists and reloads AppConfiguration")
    func configurationStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingFocusConfigTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigurationStore(fileURL: configURL)

        #expect(store.load() == AppConfiguration())

        var custom = AppConfiguration()
        custom.p0Keywords = ["必须跟进", "高优先级"]
        custom.p1Keywords = ["重要"]
        custom.p2Keywords = ["顺手记"]
        custom.stopKeywords = ["完毕"]
        custom.silenceTimeoutSeconds = 3.5
        custom.alwaysOnTop = false

        try store.save(custom)
        #expect(store.load() == custom)
    }
}
