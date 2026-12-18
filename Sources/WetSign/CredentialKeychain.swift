import Foundation
import Security

struct CredentialFile: Codable, Equatable, Sendable {
    let name: String
    let contents: Data
}

enum SigningPreferences {
    static let removeUnsupportedAppGroups = "removeUnsupportedAppGroups"
}

struct SigningCredentials: Codable, Equatable, Sendable {
    var certificate: CredentialFile?
    var profiles: [CredentialFile] = []
    var password = ""

    var isComplete: Bool { certificate != nil && !profiles.isEmpty }

    private enum CodingKeys: String, CodingKey { case certificate, profile, profiles, password }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        certificate = try values.decodeIfPresent(CredentialFile.self, forKey: .certificate)
        profiles = try values.decodeIfPresent([CredentialFile].self, forKey: .profiles)
            ?? values.decodeIfPresent(CredentialFile.self, forKey: .profile).map { [$0] } ?? []
        password = try values.decodeIfPresent(String.self, forKey: .password) ?? ""
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(certificate, forKey: .certificate)
        try values.encode(profiles, forKey: .profiles)
        try values.encode(password, forKey: .password)
    }

    mutating func addProfile(_ file: CredentialFile) throws {
        _ = try ProvisioningProfile(file)
        if !profiles.contains(where: { $0.contents == file.contents }) { profiles.append(file) }
    }

    // Both engines take the main profile first. zsign resolves child IDs
    // after rewriting Info.plist, so supply candidates for the final namespace.
    func stageProfiles(for bundleID: String, in directory: URL) throws -> [URL] {
        let main = try profile(for: bundleID)
        let root = try ProvisioningProfile(main)
        let now = Date()
        let children = profiles.compactMap { file -> (CredentialFile, ProvisioningProfile)? in
            guard let candidate = try? ProvisioningProfile(file),
                  candidate.team == root.team, candidate.expiration > now,
                  candidate.pattern.hasPrefix(bundleID + ".") ||
                    candidate.specificity(for: bundleID) != nil else { return nil }
            return (file, candidate)
        }.sorted { $0.1.expiration > $1.1.expiration }

        var seen = Set([root.pattern])
        var files = [main]
        for (file, candidate) in children where seen.insert(candidate.pattern).inserted {
            files.append(file)
        }
        return try files.enumerated().map { index, file in
            let url = directory.appendingPathComponent("profile-\(index).mobileprovision")
            guard FileManager.default.createFile(atPath: url.path, contents: file.contents,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw ProfileError(message: "Could not prepare the provisioning profiles.")
            }
            return url
        }
    }

    func profile(for bundleID: String) throws -> CredentialFile {
        let matches = profiles.compactMap { file -> (CredentialFile, Int, Date)? in
            guard let profile = try? ProvisioningProfile(file), profile.expiration > Date(),
                  let specificity = profile.specificity(for: bundleID) else { return nil }
            return (file, specificity, profile.expiration)
        }
        guard let match = matches.sorted(by: { $0.1 == $1.1 ? $0.2 > $1.2 : $0.1 > $1.1 }).first else {
            throw ProfileError(message: "No unexpired provisioning profile covers Bundle ID \(bundleID).")
        }
        return match.0
    }
}

struct ProfileError: LocalizedError {
    static func missing(_ id: String) -> Self {
        Self(message: "Add an unexpired provisioning profile for \(id) from the same team as the app.")
    }

    static func groups(_ id: String) -> Self {
        Self(message: "Could not preserve App Groups for \(id). Check that its profile allows every original group.")
    }

    let message: String
    var errorDescription: String? { message }
}

// A mobileprovision is a CMS envelope containing an XML property list.
private struct ProvisioningProfile {
    let team: String
    let pattern: String
    let expiration: Date

    init(_ file: CredentialFile) throws {
        let data = file.contents
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let appID = entitlements["application-identifier"] as? String,
              let prefixes = plist["ApplicationIdentifierPrefix"] as? [String],
              let prefix = prefixes.first(where: { appID.hasPrefix($0 + ".") }),
              let expiration = plist["ExpirationDate"] as? Date else {
            throw ProfileError(message: "Could not read provisioning profile \(file.name).")
        }
        team = (plist["TeamIdentifier"] as? [String])?.first ?? prefix
        pattern = String(appID.dropFirst(prefix.count + 1))
        self.expiration = expiration
    }

    func specificity(for bundleID: String) -> Int? {
        if pattern == bundleID { return Int.max }
        if pattern == "*" { return 0 }
        guard pattern.hasSuffix(".*") else { return nil }
        let prefix = String(pattern.dropLast())
        return bundleID.hasPrefix(prefix) && bundleID.count > prefix.count ? prefix.count : nil
    }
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
