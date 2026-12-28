import Foundation

final class Preferences {
    static let clipboardID = "iblank:clipboard"
    private let defaults: UserDefaults
    let translationKey: DeepSeekKey
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        translationKey = DeepSeekKey(defaults: defaults)
        defaults.register(defaults: ["days": 7, "aliases": [Self.clipboardID: "cb"]])
    }

    var shortcut: Shortcut {
        get {
            guard let data = defaults.data(forKey: "shortcut"),
                  let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data)
            else { return .standard }
            return shortcut
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "shortcut") }
    }

    var days: Int {
        get { max(1, defaults.integer(forKey: "days")) }
        set { if newValue > 0 { defaults.set(newValue, forKey: "days") } }
    }

    var aliases: [String: String] {
        defaults.dictionary(forKey: "aliases") as? [String: String] ?? [:]
    }

    var clipboardAlias: String { aliases[Self.clipboardID] ?? "" }

    var historyEnabled: Bool {
        get { defaults.bool(forKey: "historyEnabled") }
        set { defaults.set(newValue, forKey: "historyEnabled") }
    }

    func setAlias(_ alias: String, for id: String) -> Bool {
        let clean = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = ApplicationEntry.normalize(clean)
        guard !["设置", "iblank设置", "剪贴板", "翻译", "退出iblank", "退出", "settings", "shezhi", "quit", "quitiblank"].contains(q)
            else { return false }
        // 以目标为键，同一别名可指向多项。修改或移除时只更新当前目标。
        var updated = aliases
        updated[id] = q.isEmpty ? nil : clean
        defaults.set(updated, forKey: "aliases")
        return true
    }
}
