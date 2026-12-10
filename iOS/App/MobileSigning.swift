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
        pruneSignedFiles()
    }

    /// Signed IPAs in Documents/Signed are handoff files for the result
    /// panel, not an archive: only the newest one is kept (so it stays
    /// reachable from the Files app) and every other copy is deleted —
    /// including the Signed/<UUID>/<name> folders written by earlier
    /// versions. At launch (keeping nil) the newest existing file wins;
    /// after a signing, the fresh output is kept. Files inside the user's
    /// own Signed subfolders are left alone.
    private static func pruneSignedFiles(keeping keptURL: URL? = nil) {
        let files = FileManager.default
        guard let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let signed = documents.appendingPathComponent("Signed", isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? files.contentsOfDirectory(at: signed, includingPropertiesForKeys: keys) else { return }
        func isFile(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        var candidates: [URL] = []
        var folders: [URL] = []
        for entry in entries {
            if isFile(entry) {
                candidates.append(entry)
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && UUID(uuidString: entry.lastPathComponent) != nil {
                folders.append(entry)
                if let inside = try? files.contentsOfDirectory(at: entry, includingPropertiesForKeys: keys) {
                    candidates.append(contentsOf: inside.filter(isFile))
                }
            }
        }
        var kept = keptURL.flatMap { files.fileExists(atPath: $0.path) ? $0 : nil }
        if kept == nil, let newest = candidates.max(by: { modified($0) < modified($1) }) {
            kept = newest
            if newest.deletingLastPathComponent() != signed {
                let destination = signed.appendingPathComponent(newest.lastPathComponent)
                if files.fileExists(atPath: destination.path) { try? files.removeItem(at: destination) }
                do {
                    try files.moveItem(at: newest, to: destination)
                    kept = destination
                } catch { kept = newest }
            }
        }
        let keptPath = kept?.resolvingSymlinksInPath().path
        for candidate in candidates where candidate.resolvingSymlinksInPath().path != keptPath {
            try? files.removeItem(at: candidate)
        }
        for folder in folders
        where (try? files.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
            try? files.removeItem(at: folder)
        }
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

    static func sign(_ ipa: MobileIPA, credentials: SigningCredentials, bundleID: String, prefix: String = "") throws -> MobileIPA {
        guard let certificate = credentials.certificate, let profile = credentials.profile else {
            throw MobileFailure(message: "Choose a certificate and provisioning profile first.")
        }
        guard !credentials.password.utf8.contains(0) else { throw MobileFailure(message: "Invalid certificate password.") }
        let override = try BundleID.signingOverride(entered: bundleID, original: ipa.bundleID, prefix: prefix)
        let replacement = override?.value ?? ""
        let files = FileManager.default
        let work = try temporaryFolder()
        defer { try? files.removeItem(at: work) }
        let cert = work.appendingPathComponent("identity.p12")
        let prov = work.appendingPathComponent("profile.mobileprovision")
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard files.createFile(atPath: cert.path, contents: certificate.contents, attributes: attributes),
              files.createFile(atPath: prov.path, contents: profile.contents, attributes: attributes) else {
            throw MobileFailure(message: "Could not prepare the signing credentials.")
        }
        let name = ipa.url.deletingPathExtension().lastPathComponent + "-signed.ipa"
        let temporary = work.appendingPathComponent(name)
        let code = wet_sign_run(ipa.url.path, cert.path, prov.path, credentials.password, replacement, work.path, temporary.path)
        switch code {
        case 0: break
        case 1, 4: throw MobileFailure(message: "Could not read the IPA. Check that it is a complete iOS app archive.")
        case 2: throw MobileFailure(message: "Check the certificate, provisioning profile, and password.")
        case 3: throw MobileFailure(message: "The provisioning profile does not cover this Bundle ID.")
        case 5: throw MobileFailure(message: "Could not sign the app. Its extensions may need a matching wildcard profile.")
        default: throw MobileFailure(message: "Could not create the signed IPA.")
        }
        let signed = try MobileIPA(url: temporary)
        guard signed.bundleID == (override?.value ?? ipa.bundleID) else {
            throw MobileFailure(message: "The signed archive has an unexpected Bundle ID.")
        }
        // The fresh output is the only signed file kept in Signed/ (see
        // pruneSignedFiles); earlier signed copies are deleted below.
        let documents = try files.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = documents.appendingPathComponent("Signed", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent(name)
        do {
            if files.fileExists(atPath: output.path) { try files.removeItem(at: output) }
            try files.moveItem(at: temporary, to: output)
            let result = try MobileIPA(url: output)
            pruneSignedFiles(keeping: output)
            return result
        } catch {
            try? files.removeItem(at: output)
            throw error
        }
    }
}
