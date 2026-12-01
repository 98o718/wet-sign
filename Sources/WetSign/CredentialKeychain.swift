import Foundation
import Security

struct CredentialFile: Codable, Equatable, Sendable {
    let name: String
    let contents: Data
}

struct SigningCredentials: Codable, Equatable, Sendable {
    var certificate: CredentialFile?
    var profile: CredentialFile?
    var password = ""

    var isComplete: Bool { certificate != nil && profile != nil }
}

enum CredentialKeychain {
    private struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            switch status {
            case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
                "Unlock this device and allow Wet Sign to access its saved credentials."
            default:
                "Wet Sign could not access its saved credentials in Keychain. Add them again to continue."
            }
        }
    }

    // The file-based login Keychain also supports the locally signed build of Wet Sign.
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "local.wet.app").signing-credentials",
         kSecAttrAccount as String: "default"]
    }

    static func load() throws -> SigningCredentials? {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError(status: status == errSecSuccess ? errSecDecode : status)
        }
        guard let credentials = try? PropertyListDecoder().decode(SigningCredentials.self, from: data) else {
            throw KeychainError(status: errSecDecode)
        }
        return credentials
    }

    static func save(_ credentials: SigningCredentials) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(credentials)
        let query = item
        let value = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = "Wet Sign signing credentials"
            #if os(iOS)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            status = SecItemAdd(attributes as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
