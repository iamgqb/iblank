import AppKit

enum LaunchResult {
    case app(ApplicationEntry)
    case clipboard, translation, settings, quit
    case clip(ClipSummary)
    case calculation(String)

    static let clipboardNames = ["剪贴板", "剪贴板历史", "clipboard", "jiantieban", "jtb"]

    static func search(_ entries: [ApplicationEntry], query: String, aliases: [String: String],
                       calculation: Calculation? = nil) -> [LaunchResult] {
        let q = ApplicationEntry.normalize(query)
        guard !q.isEmpty else { return [] }
        let cb = aliases[Preferences.clipboardID].map(ApplicationEntry.normalize)
        let actions: [(LaunchResult, [String], String?)] = [
            (.clipboard, clipboardNames, cb),
            (.translation, ["翻译", "translate", "translation", "fanyi", "fy", "t"], nil),
            (.settings, ["设置", "iblank设置", "settings", "shezhi"], nil),
            (.quit, ["退出", "退出iblank", "quit", "quitiblank"], nil)
        ]
        var matches = ApplicationEntry.rankedMatches(entries, normalizedQuery: q, aliases: aliases)
            .map { (rank: $0.rank, result: LaunchResult.app($0.entry)) }
        for (action, names, alias) in actions {
            guard let rank = SearchRank.match(q, alias: alias, commands: names) else { continue }
            let position = matches.firstIndex { $0.rank > rank } ?? matches.endIndex
            matches.insert((rank, action), at: position)
        }
        var results = matches.map(\.result)
        if case .answer(let number) = calculation {
            // 手动别名仍优先，算式排在普通应用名称和模糊匹配之前。
            let position = matches.firstIndex { $0.rank >= .application(0) } ?? matches.endIndex
            results.insert(.calculation(number), at: position)
        }
        return results
    }
}

final class Launcher: NSObject, NSWindowDelegate, NSTextFieldDelegate,
                      NSTableViewDataSource, NSTableViewDelegate {
    private enum Mode { case search, clipboard, translation }
    private static let mainPrompt = "搜索应用或输入算式"
    private let panel = FloatingPanel()
    private let surface = PanelSurface(frame: .zero)
    private let translate: TranslationView.Translate
    private lazy var translation: TranslationView = {
        let view = TranslationView(field: field, translate: translate)
        view.onResize = { [weak self] in self?.layout() }
        view.showSettings = { [weak self] in self?.showPreferences?() }
        view.copyResult = { [weak self] text, close in
            try self?.history.copyResult(text)
            if close { self?.hide() }
        }
        return view
    }()
    private let field = NSTextField()
    private let searchGlyph = NSImageView()
    private let brand = NSTextField.label("iblank", size: 13, weight: .medium, color: .secondaryLabelColor)
    private let line = NSBox()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let preview = HistoryPreview()
    private let message = NSTextField.label(size: 14, color: .secondaryLabelColor)
    private let status = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let footerLine = NSBox()
    private let index: ApplicationIndex
    private let icons = ApplicationIconCache.shared
    private var aliases = [String: String]()
    private let prefs: Preferences
    private let history: HistoryService
    private let time = DateFormatter()
    private var rows: [LaunchResult] = []
    private var browsing: Bool { mode == .clipboard }
    var isTranslating: Bool { mode == .translation }
    private var mode = Mode.search {
        didSet {
            guard mode != oldValue else { return }
            if oldValue == .clipboard { preview.show(nil) }
            if oldValue == .translation {
                translation.reset()
                translation.removeFromSuperview()
            }
            let prompt: String, symbol: String
            switch mode {
            case .search:
                prompt = Self.mainPrompt
                symbol = "magnifyingglass"
                brand.stringValue = "iblank"
            case .clipboard:
                prompt = "搜索剪贴板历史"
                symbol = "clipboard"
                brand.stringValue = "剪贴板"
            case .translation:
                prompt = "输入要翻译的内容"
                symbol = "translate"
                brand.stringValue = "翻译"
                translation.provider = prefs.translationProvider
                rows = []
                table.reloadData()
                surface.addSubview(translation)
            }
            field.usesSingleLineMode = !isTranslating
            field.cell?.wraps = isTranslating
            field.lineBreakMode = isTranslating ? .byWordWrapping : .byClipping
            field.placeholderString = prompt + "…"
            field.setAccessibilityLabel(prompt)
            searchGlyph.image = .symbol(symbol, size: 21)
        }
    }
    private var returning = false
    private var waitingForCopy = false
    private var panelTop: CGFloat = 0
    private var screenArea = NSRect.zero
    private var queryVersion = 0
    private var previewVersion = 0
    private var loadingPage = false
    private var morePages = false
    private var lastSearch: DispatchWorkItem?
    private let pageSize = 70
    private var refreshing = false
    var showPreferences: (() -> Void)?
    var requestQuit: (() -> Void)?
    var isVisible: Bool { panel.isVisible }
    var isReadyForInput: Bool { panel.isKeyWindow && field.currentEditor() != nil }

    init(index: ApplicationIndex, prefs: Preferences, history: HistoryService,
         translate: TranslationView.Translate? = nil) {
        self.index = index
        self.prefs = prefs
        self.history = history
        self.translate = translate ?? { text, prompt, provider in
            let client = DeepSeek(key: prefs.translationKey(for: provider))
            return try await client.translate(text, prompt: prompt)
        }
        super.init()
        time.dateFormat = "HH:mm"
        panel.contentView = surface
        panel.delegate = self
        panel.handleKey = { [weak self] event in self?.key(event) ?? false }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 21)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.placeholderString = Self.mainPrompt + "…"
        field.delegate = self
        field.setAccessibilityLabel(Self.mainPrompt)
        panel.initialFirstResponder = field
        searchGlyph.image = .symbol("magnifyingglass", size: 21)
        searchGlyph.contentTintColor = .secondaryLabelColor
        brand.alignment = .right
        line.boxType = .separator
        footerLine.boxType = .separator
        let column = NSTableColumn(identifier: .init("result"))
        column.minWidth = 100
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = 44
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.style = .plain
        table.focusRingType = .none
        table.backgroundColor = .clear
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(singleClick)
        table.doubleAction = #selector(doubleClick)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        message.alignment = .center
        [searchGlyph, field, brand, line, scroll, preview, message, footerLine, status].forEach(surface.addSubview)
        index.onUpdate = { [weak self] in
            guard let self, self.isVisible, self.mode == .search else { return }
            self.update()
        }
        history.onChange = { [weak self] in self?.historyUpdated() }
        history.onStatus = { [weak self] in self?.updateFooter() }
    }

    func toggle() { isVisible ? hide() : open() }

    func open() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        screenArea = screen.visibleFrame
        panelTop = screenArea.maxY - min(260, screenArea.height * 0.28)
        aliases = prefs.aliases
        mode = .search
        field.stringValue = ""
        update()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func hide() {
        guard !returning else { return }
        returning = true
        defer { returning = false }
        queryVersion += 1
        previewVersion += 1
        lastSearch?.cancel()
        waitingForCopy = false
        panel.orderOut(nil)
        mode = .search
        field.stringValue = ""
        rows = []
        table.reloadData()
    }

    func windowDidResignKey(_ notification: Notification) {
        if isVisible { hide() }
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    private func key(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.keyCode {
            case 43: showPreferences?()
            case 12: requestQuit?()
            case 51 where browsing: deleteSelected()
            case 8 where isTranslating: return translation.handleKey(event)
            case 8:
                guard event.modifierFlags.intersection([.control, .option, .shift]).isEmpty,
                      field.currentEditor()?.selectedRange.length == 0,
                      rows.indices.contains(table.selectedRow),
                      case .calculation(let value) = rows[table.selectedRow] else { return false }
                if !event.isARepeat { copyCalculation(value, close: false) }
            default: return false
            }
            return true
        }
        guard !event.modifierFlags.contains(.control) else { return false }
        if event.keyCode == 53 {
            if mode == .search { hide() } else { switchTo(.search) }
            return true
        }
        if isTranslating { return translation.handleKey(event) }
        switch event.keyCode {
        case 36, 76:
            if !event.isARepeat { choose() }
        case 125, 126:
            if !rows.isEmpty {
                let delta = event.keyCode == 125 ? 1 : -1
                select(min(rows.count - 1, max(0, table.selectedRow + delta)))
            }
        default: return false
        }
        return true
    }

    private func switchTo(_ next: Mode) {
        field.abortEditing()
        field.stringValue = ""
        mode = next
        update()
        panel.makeFirstResponder(field)
    }

    private func update() {
        queryVersion += 1
        previewVersion += 1
        lastSearch?.cancel()
        morePages = false
        loadingPage = false
        if isTranslating {
            translation.sourceChanged()
        } else if browsing {
            preview.show(nil)
            rows = []
            refreshTable(emptyMessage: "正在读取…")
            if !prefs.historyEnabled {
                refreshTable(emptyMessage: "按 ⌘ , 打开设置，启用本机剪贴板历史")
                return
            }
            loadPage(offset: 0)
        } else {
            let calculation = Calculation.evaluate(field.stringValue)
            rows = LaunchResult.search(index.entries, query: field.stringValue, aliases: aliases,
                                       calculation: calculation)
            if case .problem(let issue) = calculation {
                refreshTable(emptyMessage: issue.rawValue)
            } else {
                refreshTable(emptyMessage: "未找到匹配的应用或命令")
            }
        }
    }

    private func layout() {
        let width = min(mode == .search ? 600 : 780, screenArea.width - 24)
        let fieldWidth = width - 155
        var fieldHeight: CGFloat = 31
        if isTranslating, let cell = field.cell {
            // 长原文在同一个输入框中展开，超过五行后交给系统编辑器滚动。
            let bounds = NSRect(x: 0, y: 0, width: fieldWidth, height: 128)
            fieldHeight = min(bounds.height, max(31, ceil(cell.cellSize(forBounds: bounds).height) + 3))
        }
        let header = fieldHeight + 31
        let body: CGFloat, height: CGFloat
        switch mode {
        case .search:
            let hasQuery = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            body = hasQuery ? min(8 * 44, max(1, CGFloat(rows.count)) * 44, screenArea.height - 110) : 0
            height = header + (body > 0 ? body + 16 : 0)
        case .clipboard:
            body = min(394, max(160, screenArea.height - 156))
            height = header + body + 16 + 39
        case .translation:
            body = translation.height(width: width, available: screenArea.height - header - 24)
            height = header + body
        }
        let y = max(screenArea.minY + 12, panelTop - height)
        let frame = NSRect(x: round(screenArea.midX - width / 2), y: round(y), width: width, height: height)
        if panel.frame != frame {
            panel.setFrame(frame, display: false)
            panel.invalidateShadow()
        }
        searchGlyph.frame = NSRect(x: 19, y: 19, width: 25, height: 25)
        field.frame = NSRect(x: 56, y: 16, width: fieldWidth, height: fieldHeight)
        brand.frame = NSRect(x: width - 96, y: 22, width: 75, height: 20)
        line.frame = NSRect(x: 0, y: header - 1, width: width, height: 1)
        line.isHidden = body == 0
        if isTranslating {
            translation.frame = NSRect(x: 0, y: header, width: width, height: body)
        }
        let split = browsing && !rows.isEmpty
        let listWidth = split ? round(width * 0.455) : width
        scroll.isHidden = body == 0 || rows.isEmpty
        if !scroll.isHidden {
            scroll.frame = NSRect(x: 8, y: 70, width: listWidth - 16, height: body)
            table.tableColumns.first?.width = scroll.contentSize.width
        }
        message.frame = NSRect(x: 16, y: 70 + body / 2 - 10, width: width - 32, height: 21)
        message.isHidden = isTranslating || !rows.isEmpty || body == 0
        preview.isHidden = !split
        preview.frame = NSRect(x: listWidth, y: 62, width: max(0, width - listWidth), height: body + 16)
        footerLine.isHidden = !browsing
        status.isHidden = !browsing
        footerLine.frame = NSRect(x: 0, y: height - 39, width: width, height: 1)
        status.frame = NSRect(x: 19, y: height - 28, width: width - 38, height: 18)
        if browsing { updateFooter() }
    }

    private func updateFooter() {
        if !prefs.historyEnabled {
            status.stringValue = "⌘ ,  设置        esc  返回"
        } else {
            status.stringValue = history.problem ?? "↑ ↓  切换预览        ↵  复制        ⌘ ⌫  删除        esc  返回"
        }
    }

    private func refreshTable(emptyMessage: String = "", preferred: Int = 0) {
        refreshing = true
        message.stringValue = emptyMessage
        layout()
        table.reloadData()
        if !rows.isEmpty { select(min(max(preferred, 0), rows.count - 1)) }
        refreshing = false
        if browsing { showPreview() }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private var currentClip: ClipSummary? {
        guard rows.indices.contains(table.selectedRow), case .clip(let clip) = rows[table.selectedRow] else { return nil }
        return clip
    }

    private func historyUpdated() {
        guard browsing, isVisible, !waitingForCopy else { return }
        queryVersion += 1
        lastSearch?.cancel()
        loadPage(offset: 0, replacing: true)
    }

    private func loadPage(offset: Int, replacing: Bool = false) {
        loadingPage = true
        let version = queryVersion, term = field.stringValue, days = prefs.days, limit = pageSize
        let token = DispatchWorkItem {}
        lastSearch = token
        history.perform({ store in
            try store.list(query: term, limit: limit + 1, offset: offset, days: days, cancelled: { token.isCancelled })
        }) { [weak self] result in
            guard let self, version == self.queryVersion, self.browsing else { return }
            self.loadingPage = false
            switch result {
            case .success(let page):
                let selected = self.table.selectedRow
                let selectedID = self.currentClip?.id
                let fresh = page.prefix(limit).map(LaunchResult.clip)
                if offset == 0 { self.rows = fresh } else { self.rows.append(contentsOf: fresh) }
                self.morePages = page.count > limit
                var target = offset > 0 || replacing ? max(0, selected) : 0
                if replacing, let id = selectedID,
                   let found = self.rows.firstIndex(where: { if case .clip(let c) = $0 { return c.id == id }; return false }) {
                    target = found
                }
                self.refreshTable(emptyMessage: term.isEmpty ? "还没有复制记录" : "没有匹配的记录", preferred: target)
            case .failure(let error):
                self.rows = []
                self.morePages = false
                self.refreshTable(emptyMessage: error.localizedDescription)
            }
        }
    }

    private func showPreview() {
        previewVersion += 1
        guard browsing, let current = currentClip else { preview.show(nil); return }
        let version = previewVersion, days = prefs.days
        preview.show(nil, metadata: "正在读取…")
        history.perform({ store in
            PreviewContent(item: try store.load(id: current.id, days: days))
        }) { [weak self] result in
            guard let self, self.previewVersion == version, self.browsing else { return }
            switch result {
            case .success(let content):
                let timestamp = current.copied.formatted(date: .abbreviated, time: .shortened)
                self.preview.show(content, metadata: current.kind.rawValue + "   ·   " + timestamp)
            case .failure(let error):
                self.preview.show(nil, metadata: error.localizedDescription)
            }
        }
    }

    @objc private func singleClick() {
        if table.clickedRow >= 0 { panel.makeFirstResponder(field) }
    }
    @objc private func doubleClick() {
        if table.clickedRow >= 0 { choose() }
    }

    private func choose() {
        guard rows.indices.contains(table.selectedRow), !waitingForCopy else { return }
        switch rows[table.selectedRow] {
        case .app(let item):
            hide()
            let options = NSWorkspace.OpenConfiguration()
            options.activates = true
            options.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: item.url, configuration: options) { _, error in
                if let error {
                    DispatchQueue.main.async { NSAlert(error: error).runModal() }
                }
            }
        case .clipboard:
            switchTo(.clipboard)
        case .translation:
            switchTo(.translation)
        case .settings:
            showPreferences?()
        case .quit:
            requestQuit?()
        case .calculation(let number):
            copyCalculation(number, close: true)
        case .clip(let clip):
            let days = prefs.days
            waitingForCopy = true
            history.perform({ try $0.load(id: clip.id, days: days) }) { [weak self] result in
                guard let self, self.waitingForCopy else { return }
                self.waitingForCopy = false
                guard self.browsing, self.currentClip?.id == clip.id else { return }
                do {
                    try self.history.write(result.get())
                    self.hide()
                } catch {
                    self.status.stringValue = error.localizedDescription
                }
            }
        }
    }

    private func copyCalculation(_ number: String, close: Bool) {
        func showFeedback(_ success: Bool) {
            guard rows.indices.contains(table.selectedRow) else { return }
            let cell = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: false) as? CalculationCell
            cell?.showCopyStatus(success: success)
        }
        do {
            try history.copyResult(number)
            if close { hide() } else { showFeedback(true) }
        } catch {
            showFeedback(false)
            NSSound.beep()
        }
    }

    private func deleteSelected() {
        guard let current = currentClip else { return }
        history.perform({ try $0.remove(id: current.id) }) { [weak self] result in
            switch result {
            case .success: self?.historyUpdated()
            case .failure(let error): self?.status.stringValue = error.localizedDescription
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("selection-row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? SelectionRow ?? SelectionRow()
        view.identifier = id
        return view
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if browsing && !refreshing { showPreview() }
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        lazy var cell: ResultCell = {
            let id = NSUserInterfaceItemIdentifier("result-cell")
            let view = table.makeView(withIdentifier: id, owner: nil) as? ResultCell ?? ResultCell(frame: .zero)
            view.identifier = id
            return view
        }()
        switch rows[row] {
        case .calculation(let number):
            let id = NSUserInterfaceItemIdentifier("calculation-cell")
            let view = table.makeView(withIdentifier: id, owner: nil) as? CalculationCell ?? CalculationCell(frame: .zero)
            view.identifier = id
            view.set(number) { [weak self] in self?.copyCalculation(number, close: true) }
            return view
        case .app(let entry):
            let detail = index.duplicateTitles.contains(entry.title) ? entry.url.deletingLastPathComponent().path : aliases[entry.id] ?? ""
            cell.setApplication(entry, detail: detail, icons: icons)
        case .clipboard: cell.set("剪贴板", detail: aliases[Preferences.clipboardID] ?? "", icon: .symbol("clipboard", size: 19))
        case .translation: cell.set("翻译", detail: "t", icon: .symbol("translate", size: 19))
        case .settings: cell.set("iblank 设置", detail: "⌘ ,", icon: .symbol("gearshape", size: 19))
        case .quit: cell.set("退出 iblank", detail: "", icon: .symbol("power", size: 19))
        case .clip(let clip):
            let date = Calendar.current.isDateInToday(clip.copied) ? time.string(from: clip.copied)
                : clip.copied.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
            let icon = clip.thumbnail.flatMap { NSImage(data: $0) } ?? .symbol(clip.kind.symbol, size: 19)
            cell.set(clip.title, detail: date, icon: icon)
            if row + 10 >= rows.count, morePages, !loadingPage {
                loadPage(offset: rows.count)
            }
        }
        return cell
    }
}
