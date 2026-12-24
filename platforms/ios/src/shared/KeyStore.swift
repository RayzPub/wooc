import Foundation
import Security

/// Stores the OpenAI API key and Live settings in the shared Keychain access
/// group declared first in both Wooc.entitlements and WoocKeyboard.entitlements.
enum KeyStore {
    private static let service = "org.wooc.live"
    private static let keyAccount = "openai-api-key"
    private static let settingsAccount = "live-settings"
    private static let memoryAccount = "live-memory"
    private static let logAccount = "live-debug-log"
    private static let fallbackSettingsKey = "wooc.live.settings.fallback"
    private static let fallbackMemoryKey = "wooc.live.memory.fallback"

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func loadData(account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return data
    }

    @discardableResult
    private static func saveData(_ data: Data, account: String) -> OSStatus {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> String {
        guard let data = loadData(account: keyAccount),
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    @discardableResult
    static func save(_ key: String) -> OSStatus {
        saveData(Data(key.utf8), account: keyAccount)
    }

    @discardableResult
    static func delete() -> OSStatus {
        SecItemDelete(baseQuery(account: keyAccount) as CFDictionary)
    }

    static func loadSettings() -> LiveSettings {
        if let data = loadData(account: settingsAccount),
           let decoded = try? JSONDecoder().decode(LiveSettings.self, from: data) {
            let normalized = decoded.normalized()
            if normalized.isValid { return normalized }
        }
        if let data = UserDefaults.standard.data(forKey: fallbackSettingsKey),
           let decoded = try? JSONDecoder().decode(LiveSettings.self, from: data) {
            let normalized = decoded.normalized()
            if normalized.isValid { return normalized }
        }
        return LiveSettings()
    }

    @discardableResult
    static func saveSettings(_ settings: LiveSettings) -> OSStatus {
        let normalized = settings.normalized()
        guard normalized.isValid, let data = try? JSONEncoder().encode(normalized) else {
            return errSecParam
        }
        UserDefaults.standard.set(data, forKey: fallbackSettingsKey)
        return saveData(data, account: settingsAccount)
    }

    static func loadMemory() -> LiveMemory {
        if let data = loadData(account: memoryAccount),
           let decoded = try? JSONDecoder().decode(LiveMemory.self, from: data) {
            return decoded.normalized()
        }
        if let data = UserDefaults.standard.data(forKey: fallbackMemoryKey),
           let decoded = try? JSONDecoder().decode(LiveMemory.self, from: data) {
            return decoded.normalized()
        }
        return LiveMemory()
    }

    @discardableResult
    static func saveMemory(_ memory: LiveMemory) -> OSStatus {
        let normalized = memory.normalized()
        guard let data = try? JSONEncoder().encode(normalized) else {
            return errSecParam
        }
        UserDefaults.standard.set(data, forKey: fallbackMemoryKey)
        return saveData(data, account: memoryAccount)
    }

    static func loadLog() -> String {
        guard let data = loadData(account: logAccount),
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    @discardableResult
    static func saveLog(_ text: String) -> OSStatus {
        saveData(Data(text.utf8), account: logAccount)
    }

    @discardableResult
    static func clearLog() -> OSStatus {
        SecItemDelete(baseQuery(account: logAccount) as CFDictionary)
    }
}
