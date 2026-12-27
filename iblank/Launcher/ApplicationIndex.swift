import Foundation

// 声明顺序即优先级。多个别名有相同前缀时，优先显示还需输入字符更少的那项。
enum SearchRank: Comparable {
    case exactAlias
    case exactCommand
    case aliasPrefix(length: Int)
    case application(Int)
    case commandPrefix

    static func match(_ query: String, alias: String?, commands: [String] = []) -> Self? {
        if alias == query { return .exactAlias }
        if commands.contains(query) { return .exactCommand }
        if let alias, alias.hasPrefix(query) { return .aliasPrefix(length: alias.count) }
        if commands.contains(where: { $0.hasPrefix(query) }) { return .commandPrefix }
        return nil
    }
}

struct ApplicationEntry: Equatable {
    let url: URL
    let id: String
    let title: String
    let names: Set<String>
    let pinyin: Set<String>
    let initials: Set<String>

    init(url: URL, id: String, title: String, otherNames: [String] = []) {
        self.url = url
        self.id = id
        self.title = title
        let names = Set(([title] + otherNames).map(Self.normalize).filter { !$0.isEmpty })
        self.names = names
        var full = Set<String>(), short = Set<String>()
        for name in names where name.rangeOfCharacter(from: .ideographs) != nil {
            guard let latin = name.applyingTransform(.mandarinToLatin, reverse: false) else { continue }
            let words = latin.folding(options: .diacriticInsensitive, locale: nil)
                .lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            full.insert(words.joined())
            short.insert(String(words.compactMap(\.first)))
        }
        pinyin = full
        initials = short
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    // 字符按输入顺序出现即可。优先从开头命中、跳过字符更少的名称。
    private static func subsequenceCost(_ query: String, in candidate: String) -> Int? {
        var remaining = query.makeIterator()
        guard var wanted = remaining.next() else { return nil }
        var cost = 0
        var started = false
        for character in candidate {
            if character != wanted {
                cost += started ? 1 : 2
                continue
            }
            guard let next = remaining.next() else { return cost }
            wanted = next
            started = true
        }
        return nil
    }

    private func match(_ query: String, alias: String?, allowGaps: Bool) -> SearchRank? {
        let alias = alias.map(Self.normalize)
        if let alias, let rank = SearchRank.match(query, alias: alias) { return rank }
        if names.contains(query) { return .application(0) }
        if initials.contains(query) || pinyin.contains(query) { return .application(1) }
        if names.contains(where: { $0.hasPrefix(query) }) { return .application(2) }
        if pinyin.contains(where: { $0.hasPrefix(query) }) { return .application(3) }
        if names.contains(where: { $0.contains(query) }) { return .application(4) }
        if initials.contains(where: { $0.hasPrefix(query) }) { return .application(5) }
        if pinyin.contains(where: { $0.contains(query) }) { return .application(6) }
        guard allowGaps else { return nil }

        // 每个字段独立匹配，避免把英文名的开头与拼音的结尾拼成命中。
        var best: Int?
        func consider(_ value: String, phonetic: Bool = false) {
            guard let cost = Self.subsequenceCost(query, in: value) else { return }
            let rank = 7 + cost * 2 + (phonetic ? 1 : 0)
            best = min(best ?? rank, rank)
        }
        for name in names { consider(name) }
        if let alias { consider(alias) }
        for name in initials { consider(name, phonetic: true) }
        for name in pinyin { consider(name, phonetic: true) }
        return best.map(SearchRank.application)
    }

    static func search(_ entries: [Self], query: String, aliases: [String: String]) -> [Self] {
        rankedMatches(entries, normalizedQuery: normalize(query), aliases: aliases).map(\.entry)
    }

    static func rankedMatches(_ entries: [Self], normalizedQuery q: String,
                              aliases: [String: String]) -> [(rank: SearchRank, entry: Self)] {
        guard !q.isEmpty else { return [] }
        let allowGaps = q.count >= 2
        return entries.compactMap { entry -> (rank: SearchRank, entry: Self)? in
            guard let rank = entry.match(q, alias: aliases[entry.id], allowGaps: allowGaps) else { return nil }
            return (rank, entry)
        }.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.entry.title.count != rhs.entry.title.count { return lhs.entry.title.count < rhs.entry.title.count }
            return lhs.entry.url.path < rhs.entry.url.path
        }
    }

    static func read(_ url: URL) -> Self? {
        let info = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String,
              id != Bundle.main.bundleIdentifier, id != "app.iblank.launcher",
              plist["LSBackgroundOnly"] as? Bool != true else { return nil }

        let raw = url.deletingPathExtension().lastPathComponent
        let display = FileManager.default.displayName(atPath: url.path)
        let title = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
        var alternatives = [raw]
        let fields = ["CFBundleDisplayName", "CFBundleName"]
        alternatives += fields.compactMap { plist[$0] as? String }
        for locale in ["zh_CN", "zh-Hans", "en", "English"] {
            let file = url.appendingPathComponent("Contents/Resources/\(locale).lproj/InfoPlist.strings")
            guard let contents = try? Data(contentsOf: file),
                  let table = try? PropertyListSerialization.propertyList(from: contents, format: nil)
                    as? [String: Any] else { continue }
            alternatives += fields.compactMap { table[$0] as? String }
        }
        return Self(url: url, id: id, title: title, otherNames: alternatives)
    }
}

private extension CharacterSet {
    static let ideographs = CharacterSet(charactersIn: "\u{3400}"..."\u{9fff}")
}

final class ApplicationIndex {
    private let query = NSMetadataQuery()
    private let worker = DispatchQueue(label: "app.iblank.catalog", qos: .userInitiated)
    private var watches: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    // 仅索引队列访问。通知可能成批触发，未改动的包可复用本地化名称与拼音。
    private var cache: [URL: (modified: Date, entry: ApplicationEntry)] = [:]
    private(set) var entries: [ApplicationEntry] = []
    private(set) var duplicateTitles = Set<String>()
    var onUpdate: (() -> Void)?
    static let roots = ["/Applications", "/System/Applications", "/System/Library/CoreServices/Applications",
                        NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }

    func start() {
        rebuild()
        for root in Self.roots {
            let fd = open(root.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let watch = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            watch.setEventHandler { [weak self] in self?.schedule() }
            watch.setCancelHandler { close(fd) }
            watch.resume()
            watches.append(watch)
        }
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.predicate = NSPredicate(format: "kMDItemContentType == %@", "com.apple.application-bundle")
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            NotificationCenter.default.addObserver(self, selector: #selector(schedule), name: name, object: query)
        }
        query.start()
    }

    @objc private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuild() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func rebuild() {
        var paths: [String] = []
        if query.isStarted {
            query.disableUpdates()
            paths = query.results.compactMap { ($0 as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
            query.enableUpdates()
        }
        let candidates = paths
        worker.async { [weak self] in
            guard let self else { return }
            var next: [URL: (modified: Date, entry: ApplicationEntry)] = [:]
            let fresh = Self.scan(spotlight: candidates) { url in
                let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if let cached = self.cache[url], cached.modified == stamp {
                    next[url] = cached
                    return cached.entry
                }
                guard let item = ApplicationEntry.read(url) else { return nil }
                if let stamp { next[url] = (stamp, item) }
                return item
            }
            self.cache = next
            let duplicates = Set(Dictionary(grouping: fresh, by: \.title).compactMap { $1.count > 1 ? $0 : nil })
            DispatchQueue.main.async { [weak self] in
                guard let self, self.entries != fresh else { return }
                self.entries = fresh
                self.duplicateTitles = duplicates
                self.onUpdate?()
            }
        }
    }

    static func scan(spotlight: [String], read: (URL) -> ApplicationEntry? = ApplicationEntry.read) -> [ApplicationEntry] {
        var found = Set<String>()
        let fm = FileManager.default
        for base in roots {
            guard let items = fm.enumerator(at: base, includingPropertiesForKeys: nil,
                         options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
            for case let url as URL in items {
                if url.pathExtension.lowercased() == "app" { found.insert(url.path) }
            }
        }
        for path in spotlight where path.hasSuffix(".app") {
            guard !path.contains(".app/"), !path.contains("/Contents/"), !path.contains("/.Trash/"),
                  !path.contains("/Library/Developer/"), !path.contains("/Library/Containers/"),
                  !path.contains("/DerivedData/"), !path.contains("/.build/"),
                  !path.hasPrefix("/System/Library/") else { continue }
            found.insert(path)
        }
        var seen = Set<String>()
        // 优先保留标准安装目录里的副本，避免同一应用在列表中反复出现。
        func priority(_ path: String) -> Int {
            roots.contains { path.hasPrefix($0.path + "/") } ? 0 : 1
        }
        let ordered = found.sorted { (priority($0), $0) < (priority($1), $1) }
        return ordered.compactMap { path -> ApplicationEntry? in
            guard let entry = read(URL(fileURLWithPath: path)),
                  seen.insert(entry.id).inserted else { return nil }
            return entry
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    deinit {
        pending?.cancel()
        watches.forEach { $0.cancel() }
        query.stop()
        NotificationCenter.default.removeObserver(self)
    }
}
