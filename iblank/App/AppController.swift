import AppKit

final class AppController: NSObject, NSApplicationDelegate {
    private lazy var prefs = Preferences()
    private lazy var hotkey = GlobalShortcut()
    private lazy var index = ApplicationIndex()
    private lazy var history = HistoryService(prefs: prefs)
    private lazy var launcher = Launcher(index: index, prefs: prefs, history: history)
    private var preferencesWindow: Settings?
    private var running = false
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 宿主测试独立使用临时历史库和命名剪贴板。
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil, NSClassFromString("XCTest.XCTestCase") == nil else { return }
        running = true
        installMenu()
        launcher.showPreferences = { [weak self] in self?.showSettings() }
        launcher.requestQuit = { NSApp.terminate(nil) }
        let refreshPanel = history.onStatus
        history.onStatus = { [weak self] in
            refreshPanel?()
            self?.preferencesWindow?.historyStatusChanged()
        }
        let updateResults = index.onUpdate
        index.onUpdate = { [weak self] in
            updateResults?()
            self?.preferencesWindow?.indexChanged()
        }
        hotkey.onPress = { [weak self] in
            guard let self else { return }
            if let window = self.preferencesWindow, window.isVisible, !window.prepareForSearch() { return }
            self.launcher.toggle()
        }
        let bound = hotkey.bind(prefs.shortcut)
        index.start()
        if prefs.historyEnabled { history.start() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.prefs.historyEnabled else { return }
            self.history.wake()
        }
        if !UserDefaults.standard.bool(forKey: "hasLaunched") || !bound {
            showSettings()
            UserDefaults.standard.set(true, forKey: "hasLaunched")
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if running { showSettings() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if running { history.stop() }
    }

    @objc private func showSettings() {
        let translation = launcher.isTranslating
        if launcher.isVisible { launcher.hide() }
        if preferencesWindow == nil {
            preferencesWindow = Settings(prefs: prefs, index: index, history: history, hotkey: hotkey)
            preferencesWindow?.onQuit = { NSApp.terminate(nil) }
        }
        preferencesWindow?.show(translation: translation)
    }

    private func installMenu() {
        let menu = NSMenu()
        let application = NSMenu(title: "iblank")
        let settings = application.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        application.addItem(withTitle: "退出 iblank", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for item in [application, edit] {
            let parent = NSMenuItem()
            menu.addItem(parent)
            parent.submenu = item
        }
        NSApp.mainMenu = menu
    }
}
