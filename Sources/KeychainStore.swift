import Foundation
import Security

enum KeychainKey: String, CaseIterable {
    case geminiAPIKey = "gemini_api_key"
    case groqAPIKey = "groq_api_key"
    case anthropicAPIKey = "anthropic_api_key"
    case openAIAPIKey = "openai_api_key"
    case deepgramAPIKey = "deepgram_api_key"
    case localMCPToken = "local_mcp_token"
    case godaOpsToken = "goda_ops_ingest_token"
    case licenseKey = "goda_pro_license_key"
    case trialStartTimestamp = "goda_trial_start_ts"
}

enum KeychainStore {
    private static let service = "com.goda.chat.secrets"

    static func save(_ value: String, for key: KeychainKey) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return delete(key)
        }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]

        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        return status == errSecSuccess
    }

    static func load(_ key: KeychainKey) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    @discardableResult
    static func delete(_ key: KeychainKey) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func maskedPreview(_ key: KeychainKey) -> String {
        let val = load(key)
        guard !val.isEmpty else { return "Chưa thiết lập" }
        if val.count <= 8 { return "••••" }
        return "\(val.prefix(4))••••\(val.suffix(4))"
    }
}
