import Foundation

enum TranslationProvider: String, CaseIterable {
    case deepSeek, openRouter

    var name: String {
        switch self {
        case .deepSeek: return "DeepSeek 官方"
        case .openRouter: return "OpenRouter"
        }
    }

    var endpoint: URL {
        switch self {
        case .deepSeek: return URL(string: "https://api.deepseek.com/chat/completions")!
        case .openRouter: return URL(string: "https://openrouter.ai/api/v1/chat/completions")!
        }
    }

    var keyPage: URL {
        switch self {
        case .deepSeek: return URL(string: "https://platform.deepseek.com/api_keys")!
        case .openRouter: return URL(string: "https://openrouter.ai/settings/keys")!
        }
    }

    var model: String {
        switch self {
        case .deepSeek: return "deepseek-flash"
        case .openRouter: return "deepseek/deepseek-v4.1-flash-1214"
        }
    }
}

/// 与快捷键和别名共用本机偏好。输入框负责遮挡显示，存储值为明文。
struct TranslationKey {
    let defaults: UserDefaults
    let provider: TranslationProvider
    // 官方线路沿用已保存的 deepSeekAPIKey。两个服务之间不共用密钥。
    private var name: String { provider.rawValue + "APIKey" }

    var value: String { defaults.string(forKey: name) ?? "" }

    func load() throws -> String {
        let key = value
        guard !key.isEmpty else { throw TranslationError.missingKey }
        return try Self.validated(key)
    }

    func save(_ value: String) throws {
        defaults.set(try Self.validated(value), forKey: name)
    }

    func remove() {
        defaults.removeObject(forKey: name)
    }

    private static func validated(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw TranslationError.invalidKey
        }
        return key
    }
}
