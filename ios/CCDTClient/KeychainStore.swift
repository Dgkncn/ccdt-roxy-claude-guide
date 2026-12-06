import Foundation
import Security

enum KeychainStore {
    private static let service = "com.dgkncn.ccdtclient.credentials"
    private static let tokenAccount = "service_token"
    private static let certPinPrefix = "cert_sha256_"
    private static let serverURLDefaultsKey = "ccdt.server_base_url"

    static var serverURLString: String {
        get { UserDefaults.standard.string(forKey: serverURLDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: serverURLDefaultsKey) }
    }

    static var serviceToken: String {
        get { read(account: tokenAccount) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                delete(account: tokenAccount)
            } else {
                save(trimmed, account: tokenAccount)
            }
        }
    }

    static var hasSavedCredentials: Bool {
        !serverURLString.isEmpty && !serviceToken.isEmpty
    }

    static func pinnedFingerprint(for host: String) -> String? {
        read(account: certPinPrefix + host.lowercased())
    }

    static func savePinnedFingerprint(_ sha256Hex: String, for host: String) {
        save(sha256Hex.uppercased(), account: certPinPrefix + host.lowercased())
    }

    static func clearPinnedFingerprint(for host: String) {
        delete(account: certPinPrefix + host.lowercased())
    }

    static func clearAllCredentials() {
        delete(account: tokenAccount)
        if let url = normalizedBaseURL(from: serverURLString), let host = url.host {
            clearPinnedFingerprint(for: host)
        }
    }

    static func normalizedBaseURL(from raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        for suffix in ["/api/login", "/api/session", "/api/ws", "/ws"] {
            if s.lowercased().hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
            }
        }
        while s.hasSuffix("/") {
            s.removeLast()
        }
        guard let url = URL(string: s), let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    // MARK: - Raw Keychain Operations

    private static func save(_ value: String, account: String) {
        guard let data = value.data(using: .utf8) else { return }
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            // Fallback for unsigned / sideloaded environments without custom keychain-access-groups
            UserDefaults.standard.set(value, forKey: "fallback.\(account)")
        } else {
            UserDefaults.standard.removeObject(forKey: "fallback.\(account)")
        }
    }

    private static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let str = String(data: data, encoding: .utf8) {
            return str
        }
        return UserDefaults.standard.string(forKey: "fallback.\(account)")
    }

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "fallback.\(account)")
    }
}
