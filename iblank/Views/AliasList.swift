import AppKit

struct AliasItem {
    let id: String
    let app: ApplicationEntry?
    let alias: String?

    var title: String {
        if id == Preferences.clipboardID { return "剪贴板" }
        return app?.title ?? id
    }

    static func items(entries: [ApplicationEntry], aliases: [String: String],
                      query: String = "", adding: Bool = false) -> [Self] {
        let q = ApplicationEntry.normalize(query)
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func item(_ id: String) -> Self {
            Self(id: id, app: byID[id], alias: aliases[id])
        }

        // 以已保存的标识构建列表，卸载应用后仍可以查找和移除别名。
        if q.isEmpty && !adding {
            return aliases.keys.map(item).sorted { lhs, rhs in
                let a = ApplicationEntry.normalize(lhs.alias ?? "")
                let b = ApplicationEntry.normalize(rhs.alias ?? "")
                if a != b { return a < b }
                let order = lhs.title.localizedStandardCompare(rhs.title)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
        }

        let clipboard = Preferences.clipboardID
        var ids: [String]
        if q.isEmpty {
            ids = [clipboard] + entries.map(\.id)
        } else {
            ids = LaunchResult.search(entries, query: q, aliases: aliases).compactMap { result in
                switch result {
                case .app(let app): return app.id
                case .clipboard: return clipboard
                default: return nil
                }
            }
            if !ids.contains(clipboard), LaunchResult.clipboardNames.contains(where: { $0.contains(q) }) {
                ids.append(clipboard)
            }
            if !adding {
                let found = Set(ids)
                ids += aliases.keys.filter { id in
                    !found.contains(id) && (ApplicationEntry.normalize(aliases[id] ?? "").contains(q)
                        || (byID[id] == nil && id != clipboard && ApplicationEntry.normalize(id).contains(q)))
                }.sorted()
            }
        }
        return ids.compactMap { adding && aliases[$0] != nil ? nil : item($0) }
    }
}

final class AliasList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let icons = ApplicationIconCache.shared
    private var items: [AliasItem] = []
    private var updating = false
    var onSelect: (() -> Void)?
    var onEdit: (() -> Void)?
    var selected: AliasItem? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        let column = NSTableColumn(identifier: .init("alias"))
        column.resizingMask = .autoresizingMask
        column.width = frameRect.width
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 39
        table.intercellSpacing = .zero
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(edit)
        table.setAccessibilityLabel("应用和剪贴板别名")
        documentView = table
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    func show(_ rows: [AliasItem], selecting id: String?) {
        updating = true
        items = rows
        table.reloadData()
        if !items.isEmpty {
            select(items.firstIndex(where: { $0.id == id }) ?? 0)
        }
        updating = false
        onSelect?()
    }

    func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        select(min(items.count - 1, max(0, table.selectedRow + delta)))
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func edit() { if table.clickedRow >= 0 { onEdit?() } }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !updating { onSelect?() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("alias-row")
        let view = table.makeView(withIdentifier: id, owner: nil) as? SelectionRow ?? SelectionRow()
        view.identifier = id
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("alias-cell")
        let cell = table.makeView(withIdentifier: id, owner: nil) as? ResultCell ?? ResultCell(frame: .zero)
        cell.identifier = id
        let item = items[row]
        let detail = item.alias ?? "未设置"
        if let app = item.app {
            cell.setApplication(app, detail: detail, icons: icons)
        } else if item.id == Preferences.clipboardID {
            cell.set(item.title, detail: detail, icon: .symbol("clipboard", size: 19))
        } else {
            cell.set("未找到应用 · " + item.title, detail: detail, icon: .symbol("questionmark.app", size: 19))
        }
        cell.toolTip = [item.app?.url.path ?? item.title, item.alias].compactMap { $0 }.joined(separator: "\n")
        return cell
    }
}
