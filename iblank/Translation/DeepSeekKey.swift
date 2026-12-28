import Foundation

/// 与快捷键和别名共用本机偏好。输入框负责遮挡显示，存储值为明文。
struct DeepSeekKey {
    let defaults: UserDefaults
    private static let name = "deepSeekAPIKey"

    var value: String { defaults.string(forKey: Self.name) ?? "" }

    func load() throws -> String {
        let key = value
        guard !key.isEmpty else { throw TranslationError.missingKey }
        return try Self.validated(key)
    }

    func save(_ value: String) throws {
        defaults.set(try Self.validated(value), forKey: Self.name)
    }

    func remove() {
        defaults.removeObject(forKey: Self.name)
    }

    private static func validated(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw TranslationError.invalidKey
        }
        return key
    }
}
