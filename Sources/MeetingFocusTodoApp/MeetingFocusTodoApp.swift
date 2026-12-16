import AppKit
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: MeetingTodoViewModel!
    private var mainWindowController: MainWindowController!
    private var preferencesController: PreferencesWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        viewModel = MeetingTodoViewModel()
        mainWindowController = MainWindowController(viewModel: viewModel) { [weak self] in
            self?.openPreferences()
        }
        setupMainMenu()
        mainWindowController.showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stopListening()
    }

    // MARK: - Menu Bar

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Jot")
        appMenu.addItem(withTitle: "偏好设置…", action: #selector(openPreferencesAction), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Jot", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Jot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit Menu (enables standard Cut/Copy/Paste/Undo/Select All in text fields & source editor)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Actions Menu
        let actionsMenuItem = NSMenuItem()
        let actionsMenu = NSMenu(title: "记录与文档")
        let listenItem = actionsMenu.addItem(withTitle: "开始/停止监听", action: #selector(toggleListeningAction), keyEquivalent: "l")
        listenItem.keyEquivalentModifierMask = [.command, .shift]

        let pinItem = actionsMenu.addItem(withTitle: "切换窗口置顶", action: #selector(toggleAlwaysOnTopAction), keyEquivalent: "t")
        pinItem.keyEquivalentModifierMask = [.command, .shift]

        let compactItem = actionsMenu.addItem(withTitle: "切换精简模式", action: #selector(toggleCompactModeAction), keyEquivalent: "m")
        compactItem.keyEquivalentModifierMask = [.command, .shift]

        actionsMenu.addItem(.separator())

        let copyItem = actionsMenu.addItem(withTitle: "复制全部内容", action: #selector(copyMarkdownAction), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command, .shift]

        let newDocItem = actionsMenu.addItem(withTitle: "新建本次会议文档", action: #selector(createNewDocAction), keyEquivalent: "n")
        newDocItem.keyEquivalentModifierMask = [.command, .shift]

        let revealItem = actionsMenu.addItem(withTitle: "在 Finder 中显示文档", action: #selector(revealDocAction), keyEquivalent: "o")
        revealItem.keyEquivalentModifierMask = [.command, .shift]

        let reloadItem = actionsMenu.addItem(withTitle: "从文件重新加载", action: #selector(reloadDocAction), keyEquivalent: "r")
        reloadItem.keyEquivalentModifierMask = [.command, .shift]

        actionsMenuItem.submenu = actionsMenu
        mainMenu.addItem(actionsMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func openPreferences() {
        if let existing = preferencesController {
            existing.showPreferences(relativeTo: mainWindowController.window)
            return
        }
        let controller = PreferencesWindowController(viewModel: viewModel) { [weak self] in
            self?.preferencesController = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        self.preferencesController = controller
        controller.showPreferences(relativeTo: mainWindowController.window)
    }

    @objc private func openPreferencesAction() { openPreferences() }
    @objc private func toggleListeningAction() { viewModel.toggleListening() }
    @objc private func toggleAlwaysOnTopAction() { viewModel.toggleAlwaysOnTop() }
    @objc private func toggleCompactModeAction() { viewModel.toggleCompactMode() }
    @objc private func copyMarkdownAction() { viewModel.copyMarkdownToClipboard() }
    @objc private func createNewDocAction() { viewModel.createNewMeetingDocument() }
    @objc private func revealDocAction() { viewModel.revealMarkdownInFinder() }
    @objc private func reloadDocAction() { viewModel.loadMarkdownFromDisk() }
}

@main
enum JotApplicationEntry {
    static func main() {
        // Reduce unnecessary system heuristic helpers
        UserDefaults.standard.register(defaults: [
            "NSAutoFillHeuristicControllerEnabled": false
        ])
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
