import Foundation
import UIKit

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
            self.icon = UIImage(data: raw)?.pngData() ?? raw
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
        let documents = try files.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = documents.appendingPathComponent("Signed", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent(name)
        do {
            try files.moveItem(at: temporary, to: output)
            return try MobileIPA(url: output)
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }
}
