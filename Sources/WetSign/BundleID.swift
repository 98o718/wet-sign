import Foundation

struct BundleID: Sendable {
    static let prefixPreferenceKey = "bundleIDPrefix"

    let value: String

    init?(_ value: String) {
        guard value.range(of: #"\A[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\z"#, options: .regularExpression) != nil else {
            return nil
        }
        self.value = value
    }

    static func normalizedPrefix(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let namespace = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
        guard let prefix = BundleID(namespace) else { return nil }
        return prefix.value + "."
    }

    static func signingOverride(entered: String, original: String?, prefix: String) throws -> BundleID? {
        try signingResolution(entered: entered, original: original, prefix: prefix).override
    }

    static func signingResolution(entered: String, original: String?, prefix: String) throws -> SigningResolution {
        guard let prefix = normalizedPrefix(prefix) else { throw ValidationError.invalidPrefix }
        let entered = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let identifier = entered.isEmpty ? original : entered else {
            guard prefix.isEmpty else { throw ValidationError.missingBundleID }
            return SigningResolution(override: nil, addedPrefix: nil)
        }
        let addedPrefix = prefix.isEmpty || identifier.hasPrefix(prefix) ? nil : prefix
        let resolved = (addedPrefix ?? "") + identifier
        guard resolved != original else { return SigningResolution(override: nil, addedPrefix: addedPrefix) }
        guard let override = BundleID(resolved) else { throw ValidationError.invalidBundleID }
        return SigningResolution(override: override, addedPrefix: addedPrefix)
    }

    struct SigningResolution {
        let override: BundleID?
        let addedPrefix: String?
    }

    enum ValidationError: LocalizedError {
        case invalidPrefix, missingBundleID, invalidBundleID

        var errorDescription: String? {
            switch self {
            case .invalidPrefix: "Enter a Bundle ID prefix such as com. or com.example. in Settings."
            case .missingBundleID: "Could not read the original Bundle ID. Enter a Bundle ID to apply the prefix."
            case .invalidBundleID: "Enter a valid Bundle ID, such as com.example.app."
            }
        }
    }
}
