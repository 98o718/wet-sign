import Foundation

struct MobileFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

struct MobileIPA: Sendable {
    let url: URL
    let name: String
    let bundleID: String
    let version: String
    let icon: Data?

    init(url: URL) throws {
        var plistBytes = [CChar](repeating: 0, count: 4 * 1024 * 1024 + 1)
        let length = plistBytes.withUnsafeMutableBufferPointer { buffer in
            wet_sign_read_ipa_info(url.path, buffer.baseAddress, buffer.count)
        }
        guard length > 0,
              let plist = try PropertyListSerialization.propertyList(from: Data(bytes: plistBytes, count: Int(length)), format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw MobileFailure(message: "This IPA does not contain a readable iOS app.")
        }
        self.url = url
        self.bundleID = bundleID
        self.name = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        self.version = (plist["CFBundleShortVersionString"] as? String) ?? (plist["CFBundleVersion"] as? String) ?? "1"
        var iconBytes = [CChar](repeating: 0, count: 4 * 1024 * 1024)
        let iconLength = iconBytes.withUnsafeMutableBufferPointer { buffer in
            wet_sign_read_ipa_icon(url.path, buffer.baseAddress, buffer.count)
        }
        if iconLength > 0 {
            let raw = Data(bytes: iconBytes, count: Int(iconLength))
            // Xcode stores icons in Apple's CgBI PNG variant, which browsers cannot decode.
            self.icon = IconNormalize.standardPNG(raw) ?? raw
        } else {
            self.icon = nil
        }
    }
}

/// A signed IPA stored in Documents/Signed, as listed in the Library tab.
struct StoredSignedIPA: Identifiable {
    let url: URL
    let name: String
    let version: String?
    let bundleID: String?
    let icon: Data?
    let size: Int64
    let modified: Date?

    var id: URL { url }
}

enum MobileSigning {
    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WetSign-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Removes leftovers from a previous process; call once at launch,
    /// before any import or signing starts. Imported IPA copies live in
    /// WetSign-* folders in tmp and were only deleted when replaced within
    /// the same session, so copies from earlier launches accumulated
    /// without bound (each launch lost the in-memory reference to them).
    static func cleanupFromPreviousLaunch() {
        let files = FileManager.default
        let tmp = files.temporaryDirectory
        if let entries = try? files.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix("WetSign-") {
                try? files.removeItem(at: entry)
            }
        }
        migrateLegacySignedFiles()
    }

    private static func signedDirectory() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Signed", isDirectory: true)
    }

    /// Earlier versions stored every signed IPA in Signed/<UUID>/<name>,
    /// so re-signing the same IPA left one full copy per run in Documents.
    /// Collapse those into Signed/<name>, keeping the newest copy per name;
    /// the files themselves stay put for the Library tab to list.
    private static func migrateLegacySignedFiles() {
        let files = FileManager.default
        guard let signed = signedDirectory() else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(at: signed, includingPropertiesForKeys: keys) else { return }
        var legacy: [(name: String, url: URL, modified: Date)] = []
        var folders: [URL] = []
        for entry in entries
        where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && UUID(uuidString: entry.lastPathComponent) != nil {
            folders.append(entry)
            guard let inside = try? files.contentsOfDirectory(at: entry, includingPropertiesForKeys: keys) else { continue }
            for file in inside where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                legacy.append((file.lastPathComponent, file, modified))
            }
        }
        for file in legacy.sorted(by: { $0.modified > $1.modified }) {
            let destination = signed.appendingPathComponent(file.name)
            if files.fileExists(atPath: destination.path) {
                try? files.removeItem(at: file.url)
            } else {
                try? files.moveItem(at: file.url, to: destination)
            }
        }
        for folder in folders
        where (try? files.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
            try? files.removeItem(at: folder)
        }
    }

    /// All signed IPAs stored in Signed/, newest first, for the Library tab.
    static func storedSignedIPAs() -> [StoredSignedIPA] {
        let files = FileManager.default
        guard let signed = signedDirectory(),
              let entries = try? files.contentsOfDirectory(at: signed,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { return [] }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var stored: [StoredSignedIPA] = []
        for entry in entries where entry.pathExtension.lowercased() == "ipa" {
            guard let values = try? entry.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            let info = try? MobileIPA(url: entry)
            stored.append(StoredSignedIPA(
                url: entry,
                name: info?.name ?? entry.deletingPathExtension().lastPathComponent,
                version: info?.version,
                bundleID: info?.bundleID,
                icon: info?.icon,
                size: Int64(values.fileSize ?? 0),
                modified: values.contentModificationDate))
        }
        return stored.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    static func deleteStoredSignedIPA(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    static func importIPA(_ source: URL) throws -> MobileIPA {
        let files = FileManager.default
        let directory = try temporaryFolder()
        do {
            let local = directory.appendingPathComponent(source.lastPathComponent)
            try readSelectedFile(source) { try files.copyItem(at: $0, to: local) }
            return try MobileIPA(url: local)
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    static func credential(_ source: URL) throws -> CredentialFile {
        let data = try readSelectedFile(source) { try Data(contentsOf: $0) }
        return CredentialFile(name: source.lastPathComponent, contents: data)
    }

    private static func readSelectedFile<T>(_ url: URL, read: (URL) throws -> T) throws -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw MobileFailure(message: "Choose a file.")
                }
                return try read(file)
            }
        }
        if let result { return try result.get() }
        throw coordinationError ?? CocoaError(.fileReadUnknown) as NSError
    }

    static func sign(_ ipa: MobileIPA, credentials: SigningCredentials, bundleID: String, prefix: String = "",
                     removeUnsupportedAppGroups: Bool = false) throws -> MobileIPA {
        guard let certificate = credentials.certificate else {
            throw MobileFailure(message: "Choose a certificate and provisioning profile first.")
        }
        guard !credentials.password.utf8.contains(0) else { throw MobileFailure(message: "Invalid certificate password.") }
        let override = try BundleID.signingOverride(entered: bundleID, original: ipa.bundleID, prefix: prefix)
        let replacement = override?.value ?? ""
        let files = FileManager.default
        let work = try temporaryFolder()
        defer { try? files.removeItem(at: work) }
        let cert = work.appendingPathComponent("identity.p12")
        let profiles = try credentials.stageProfiles(for: override?.value ?? ipa.bundleID, in: work)
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard files.createFile(atPath: cert.path, contents: certificate.contents, attributes: attributes) else {
            throw MobileFailure(message: "Could not prepare the signing credentials.")
        }
        // Re-signing an already-signed file (e.g. from the Library) keeps
        // its name instead of growing another "-signed" suffix each time.
        let baseName = ipa.url.deletingPathExtension().lastPathComponent
        let trimmedBase = baseName.hasSuffix("-signed") ? String(baseName.dropLast("-signed".count)) : baseName
        let name = trimmedBase + "-signed.ipa"
        let temporary = work.appendingPathComponent(name)
        var failedID = [CChar](repeating: 0, count: 256)
        let code = wet_sign_run(ipa.url.path, cert.path, profiles.count, credentials.password,
                                replacement, work.path, temporary.path, removeUnsupportedAppGroups ? 1 : 0,
                                &failedID, failedID.count)
        let component = failedID.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        switch code {
        case 0: break
        case 1, 4: throw MobileFailure(message: "Could not read the IPA. Check that it is a complete iOS app archive.")
        case 2: throw MobileFailure(message: "Check the certificate, provisioning profile, and password.")
        case 3: throw MobileFailure(message: "The provisioning profile does not cover this Bundle ID.")
        case 5: throw MobileFailure(message: "Could not sign the app.")
        case 7: throw ProfileError.missing(component)
        case 8: throw ProfileError.groups(component)
        default: throw MobileFailure(message: "Could not create the signed IPA.")
        }
        let signed = try MobileIPA(url: temporary)
        guard signed.bundleID == (override?.value ?? ipa.bundleID) else {
            throw MobileFailure(message: "The signed archive has an unexpected Bundle ID.")
        }
        // Signed IPAs stay in Signed/ for the Library tab; writing to a
        // per-name path replaces the previous copy of the same IPA instead
        // of leaving another one behind.
        let documents = try files.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = documents.appendingPathComponent("Signed", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent(name)
        do {
            if files.fileExists(atPath: output.path) { try files.removeItem(at: output) }
            try files.moveItem(at: temporary, to: output)
            return try MobileIPA(url: output)
        } catch {
            try? files.removeItem(at: output)
            throw error
        }
    }
}
