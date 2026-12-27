import AppKit
import ServiceManagement

private final class TopDownView: NSView {
    override var isFlipped: Bool { true }
}

private final class ShortcutWindow: NSWindow {
    var capture: ((NSEvent) -> Void)?
    var localShortcut: ((NSEvent) -> Bool)?

    private func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, attachedSheet == nil else { return false }
        if let capture { capture(event); return true }
        return localShortcut?(event) == true
    }
    override func sendEvent(_ event: NSEvent) {
        if !handle(event) { super.sendEvent(event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }
}

final class Settings: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    private let prefs: Preferences
    private let history: HistoryService
    private let index: ApplicationIndex
    private let hotkey: GlobalShortcut
    private let window = ShortcutWindow(contentRect: NSRect(x: 0, y: 0, width: 544, height: 520),
                                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let root = TopDownView()
    private let general = TopDownView()
    private let aliases = TopDownView()
    private let tabs = NSSegmentedControl(labels: ["通用", "搜索别名"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let record = NSButton()
    private let keyHint = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let autoStart = NSButton(checkboxWithTitle: "登录 Mac 后自动启动", target: nil, action: nil)
    private let status = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let historyButton = NSButton()
    private let days = NSTextField()
    private let noteDays = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let clearButton = NSButton()
    private let search = NSSearchField()
    private let list = AliasList(frame: NSRect(x: 30, y: 59, width: 484, height: 195))
    private let listTitle = NSTextField.label(size: 15, weight: .semibold)
    private let emptyList = NSTextField.label(size: 13, color: .secondaryLabelColor)
    private let addButton = NSButton()
    private let removeButton = NSButton()
    private let saveButton = NSButton()
    private let alias = NSTextField()
    private let aliasHint = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private var addingAlias = false
    private var listener: NSObjectProtocol?
    var onQuit: (() -> Void)?
    var isVisible: Bool { window.isVisible }

    init(prefs: Preferences, index: ApplicationIndex, history: HistoryService, hotkey: GlobalShortcut) {
        self.prefs = prefs
        self.index = index
        self.history = history
        self.hotkey = hotkey
        super.init()
        window.contentView = root
        window.title = "iblank 设置"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.localShortcut = { [weak hotkey] event in
            guard let current = hotkey?.current, let key = Shortcut(event: event),
                  current.key == key.key, current.modifiers == key.modifiers else { return false }
            if !event.isARepeat { hotkey?.onPress?() }
            return true
        }
        window.center()
        let icon = NSImageView()
        icon.image = NSApplication.shared.applicationIconImage
        put(icon, root, 25, 19, 63, 63)
        put(NSTextField.label("iblank", size: 23, weight: .semibold), root, 100, 23, 180, 29)
        put(NSTextField.label("应用搜索、计算与剪贴板历史", size: 13, color: .secondaryLabelColor), root, 100, 55, 210, 21)
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(changeTab)
        put(tabs, root, 323, 36, 189, 32)
        general.frame = NSRect(x: 0, y: 96, width: 544, height: 354)
        aliases.frame = general.frame
        root.addSubview(general)
        root.addSubview(aliases)
        aliases.isHidden = true
        rule(root, 94)
        rule(root, 454)
        put(NSTextField.label("面板内按 ⌘ , 打开设置", size: 12, color: .secondaryLabelColor), root, 30, 478, 225, 20)
        button(NSButton(), "退出 iblank", root, 294, 470, 121, #selector(quit))
        button(NSButton(), "完成", root, 420, 470, 99, #selector(done))
        makeGeneral()
        makeAliases()
        listener = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            self?.refreshLogin()
        }
    }

    deinit {
        if let listener { NotificationCenter.default.removeObserver(listener) }
    }

    private func put(_ view: NSView, _ parent: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        view.frame = NSRect(x: x, y: y, width: w, height: h)
        parent.addSubview(view)
    }

    private func rule(_ parent: NSView, _ y: CGFloat) {
        let separator = NSBox()
        separator.boxType = .separator
        put(separator, parent, 30, y, 484, 1)
    }

    private func button(_ button: NSButton, _ title: String, _ parent: NSView, _ x: CGFloat, _ y: CGFloat,
                        _ w: CGFloat, _ action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
        put(button, parent, x, y, w, 32)
    }

    private func makeGeneral() {
        put(NSTextField.label("呼出主面板", size: 14, weight: .medium), general, 30, 24, 142, 22)
        button(record, prefs.shortcut.display, general, 245, 16, 159, #selector(capture))
        button(NSButton(), "恢复默认", general, 407, 16, 113, #selector(reset))
        put(keyHint, general, 30, 53, 485, 21)
        autoStart.target = self
        autoStart.action = #selector(toggleLogin)
        put(autoStart, general, 29, 83, 345, 24)
        rule(general, 124)
        put(NSTextField.label("剪贴板历史", size: 15, weight: .semibold), general, 30, 147, 160, 22)
        button(historyButton, "开启本机历史", general, 350, 139, 170, #selector(enableHistory))
        let info = NSTextField(wrappingLabelWithString: "在主面板输入「剪贴板」后按回车查看。开启后，文本、图片和文件引用等会加密保存在本机。密码和验证码也可能被记录并显示在预览中。")
        info.font = .systemFont(ofSize: 13)
        info.textColor = .secondaryLabelColor
        put(info, general, 30, 181, 483, 52)
        put(NSTextField.label("保留时间", size: 14), general, 30, 246, 105, 22)
        days.alignment = .right
        days.usesSingleLineMode = true
        days.setAccessibilityLabel("保留天数")
        days.target = self
        days.action = #selector(saveDays)
        put(days, general, 256, 242, 108, 26)
        put(NSTextField.label("天", size: 13), general, 374, 247, 24, 22)
        button(NSButton(), "应用", general, 408, 238, 112, #selector(saveDays))
        put(noteDays, general, 30, 277, 480, 20)
        put(status, general, 30, 317, 341, 22)
        button(clearButton, "清空历史…", general, 381, 310, 139, #selector(clearAll))
    }

    private func makeAliases() {
        put(listTitle, aliases, 30, 22, 126, 24)
        search.placeholderString = "搜索应用或别名"
        search.setAccessibilityLabel("搜索应用或别名")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        put(search, aliases, 159, 16, 244, 31)
        button(addButton, "添加", aliases, 415, 15, 99, #selector(toggleAliasList))
        addButton.imagePosition = .imageLeading
        list.onSelect = { [weak self] in self?.chooseApplication() }
        list.onEdit = { [weak self] in self?.focusAlias() }
        aliases.addSubview(list)
        emptyList.alignment = .center
        put(emptyList, aliases, 40, 147, 464, 22)
        put(NSTextField.label("别名", size: 14), aliases, 30, 277, 44, 23)
        alias.placeholderString = "输入搜索别名"
        alias.setAccessibilityLabel("搜索别名")
        alias.usesSingleLineMode = true
        alias.target = self
        alias.action = #selector(saveAlias)
        alias.delegate = self
        put(alias, aliases, 79, 272, 253, 27)
        button(removeButton, "移除", aliases, 344, 269, 80, #selector(removeAlias))
        button(saveButton, "保存", aliases, 434, 269, 80, #selector(saveAlias))
        put(aliasHint, aliases, 30, 312, 484, 22)
    }

    func show() {
        tabs.selectedSegment = 0
        changeTab()
        days.stringValue = String(prefs.days)
        noteDays.stringValue = "输入正整数天数。到期后自动清理，不设容量上限。"
        refreshShortcut()
        refreshLogin()
        refreshHistory()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func close() { window.close() }
    func prepareForSearch() -> Bool {
        guard window.attachedSheet == nil else { return false }
        if window.capture != nil {
            refreshShortcut()
            return false
        }
        close()
        return true
    }
    func windowWillClose(_ notification: Notification) { window.capture = nil }
    func windowDidResignKey(_ notification: Notification) { refreshShortcut() }

    @objc private func changeTab() {
        refreshShortcut()
        general.isHidden = tabs.selectedSegment == 1
        aliases.isHidden = !general.isHidden
        if !aliases.isHidden {
            addingAlias = false
            search.stringValue = ""
            filterAliases()
            window.makeFirstResponder(search)
        }
    }

    @objc private func done() { close() }
    @objc private func quit() { onQuit?() }

    private func refreshShortcut() {
        window.capture = nil
        record.title = prefs.shortcut.display
        keyHint.textColor = hotkey.current == nil ? .systemOrange : .secondaryLabelColor
        if hotkey.current == nil {
            keyHint.stringValue = "快捷键不可用，请检查聚焦和其他启动器，点击上方按钮重新录入。"
        } else if hotkey.isShared {
            keyHint.stringValue = "已注册 \(prefs.shortcut.display)。如有其他启动器同时弹出，请更改其中一个快捷键。"
        } else {
            keyHint.stringValue = "按 \(prefs.shortcut.display) 呼出搜索框，输入「剪贴板」可进入历史。"
        }
    }

    private func changeShortcut(_ value: Shortcut) {
        if hotkey.bind(value) {
            prefs.shortcut = value
            refreshShortcut()
        } else {
            refreshShortcut()
            keyHint.textColor = .systemOrange
            keyHint.stringValue = "这个组合键已被占用或无法注册，原设置已保留。"
        }
    }

    @objc private func capture() {
        record.title = "请按组合键…"
        keyHint.stringValue = "使用 ⌘、⌃ 或 ⌥ 搭配字母、数字或空格。按 esc 取消。"
        window.capture = { [weak self] event in
            if event.keyCode == 53 { self?.refreshShortcut(); return }
            if let value = Shortcut(event: event) { self?.changeShortcut(value) }
        }
    }
    @objc private func reset() { changeShortcut(.standard) }
    private func refreshLogin() {
        let state = SMAppService.mainApp.status
        autoStart.state = state == .enabled ? .on : .off
        autoStart.title = state == .requiresApproval ? "登录项需要在系统设置中允许，点击查看" : "登录 Mac 后自动启动"
    }
    @objc private func toggleLogin() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled: try SMAppService.mainApp.unregister()
            case .requiresApproval: break
            default: try SMAppService.mainApp.register()
            }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { NSAlert(error: error).beginSheetModal(for: window) }
        refreshLogin()
    }

    private func refreshHistory() {
        historyButton.isHidden = history.recording
        historyButton.title = prefs.historyEnabled ? "重新连接" : "开启本机历史"
        status.stringValue = history.problem ?? (history.recording ? "已开启 · 仅保存在本机" : "尚未开始记录")
        status.toolTip = history.problem
        clearButton.isEnabled = prefs.historyEnabled
    }
    func historyStatusChanged() { refreshHistory() }
    func indexChanged() {
        if isVisible && !aliases.isHidden && alias.currentEditor() == nil && !saveButton.isEnabled {
            filterAliases(selecting: list.selected?.id)
        }
    }
    @objc private func enableHistory() {
        prefs.historyEnabled = true
        status.stringValue = "正在连接…"
        history.start()
    }

    @objc private func saveDays() {
        let raw = days.stringValue.trimmingCharacters(in: .whitespaces)
        guard let count = Int(raw), count > 0 else {
            noteDays.stringValue = "保留时间应为正整数。"
            return
        }
        let save = { [weak self] in
            guard let self else { return }
            self.prefs.days = count
            self.days.stringValue = String(count)
            self.noteDays.stringValue = "已保存。按最近一次复制时间保留 \(count) 天。"
            if self.prefs.historyEnabled { self.history.purge() }
        }
        if count < prefs.days && prefs.historyEnabled {
            confirm("将保留时间缩短到 \(count) 天？", "超过此期限的历史会被立即清理，原文件不受影响。", action: "缩短并清理", then: save)
        } else { save() }
    }

    @objc private func clearAll() {
        confirm("清空所有历史记录？", "此操作无法撤销，原文件和当前系统剪贴板不受影响。", action: "清空") { [weak self] in
            self?.history.perform({ try $0.clear() }) { [weak self] result in
                switch result {
                case .success:
                    self?.history.onChange?()
                    self?.status.stringValue = "已清空历史"
                case .failure(let error):
                    self?.status.stringValue = error.localizedDescription
                }
            }
        }
    }

    private func confirm(_ prompt: String, _ text: String, action: String, then: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        alert.informativeText = text
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: action).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { response in if response == .alertSecondButtonReturn { then() } }
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSSearchField) === search {
            filterAliases()
        } else if (obj.object as? NSTextField) === alias {
            updateAliasEditor()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === search, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): list.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): list.moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): focusAlias()
        default: return false
        }
        return true
    }

    private var showingSaved: Bool {
        !addingAlias && ApplicationEntry.normalize(search.stringValue).isEmpty
    }

    @objc private func toggleAliasList() {
        addingAlias = showingSaved
        search.stringValue = ""
        filterAliases()
        window.makeFirstResponder(search)
    }

    private func filterAliases(selecting id: String? = nil) {
        let rows = AliasItem.items(entries: index.entries, aliases: prefs.aliases,
                                   query: search.stringValue, adding: addingAlias)
        listTitle.stringValue = showingSaved ? "已设置 \(rows.count) 项" : (addingAlias ? "添加别名" : "搜索结果 \(rows.count)")
        addButton.title = showingSaved ? "添加" : "返回列表"
        addButton.image = showingSaved ? .symbol("plus", size: 12) : nil
        emptyList.isHidden = !rows.isEmpty
        emptyList.stringValue = showingSaved ? "还没有别名，点「添加」选择应用或剪贴板" : "没有匹配的项目"
        list.show(rows, selecting: id)
    }

    private func chooseApplication() {
        alias.isEnabled = list.selected != nil
        alias.stringValue = list.selected?.alias ?? ""
        updateAliasEditor()
    }

    private func focusAlias() {
        guard alias.isEnabled else { return }
        window.makeFirstResponder(alias)
        alias.selectText(nil)
    }

    private func updateAliasEditor() {
        let value = alias.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        saveButton.isEnabled = list.selected != nil && value != (list.selected?.alias ?? "")
        removeButton.isEnabled = list.selected?.alias != nil
        aliasHint.textColor = .secondaryLabelColor
        aliasHint.stringValue = "多个应用和剪贴板可以共用同一个别名，搜索时用 ↑ ↓ 选择。"
    }

    @objc private func saveAlias() {
        guard saveButton.isEnabled else { return }
        applyAlias(alias.stringValue)
    }

    @objc private func removeAlias() {
        guard list.selected?.alias != nil else { return }
        applyAlias("")
    }

    private func applyAlias(_ value: String) {
        guard let item = list.selected else { return }
        guard prefs.setAlias(value, for: item.id) else {
            aliasHint.textColor = .systemOrange
            aliasHint.stringValue = "这个名称已保留给内置命令，请换一个别名。"
            return
        }
        let removed = prefs.aliases[item.id] == nil
        window.makeFirstResponder(search)
        search.stringValue = ""
        addingAlias = false
        filterAliases(selecting: item.id)
        aliasHint.stringValue = removed ? "已移除「\(item.title)」的别名。" : "已保存「\(item.title)」的别名。"
    }
}
