import Darwin
import Foundation

struct SigningRequest: Sendable {
    let engine: URL
    let ipa: URL
    let credentials: SigningCredentials
    let bundleID: BundleID?
    let originalBundleID: String?
    let output: URL
    var removeUnsupportedAppGroups = false
}

struct SigningFailure: LocalizedError {
    var message: String

    var errorDescription: String? { message }
}

enum SigningRunner {
    static func bundledEngine(in bundle: Bundle = .main) -> URL? {
        guard let engine = bundle.url(forAuxiliaryExecutable: "zsign"), isExecutable(engine) else { return nil }
        return engine
    }

    private static func isExecutable(_ url: URL) -> Bool {
        let file = url.resolvingSymlinksInPath()
        return (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isExecutableFile(atPath: url.path)
    }

    static func sign(_ request: SigningRequest) throws {
        let files = FileManager.default
        let ipa = request.ipa.resolvingSymlinksInPath()
        guard (try? ipa.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              files.isReadableFile(atPath: ipa.path) else {
            throw SigningFailure(message: "Could not read the IPA file \(request.ipa.lastPathComponent).")
        }
        guard !sameFile(ipa, request.output) else {
            throw SigningFailure(message: "Choose a different name for the signed IPA.")
        }
        guard let certificate = request.credentials.certificate else {
            throw SigningFailure(message: "Choose a certificate and a provisioning profile.")
        }
        guard let finalBundleID = request.bundleID?.value ?? request.originalBundleID, !finalBundleID.isEmpty else {
            throw SigningFailure(message: "Could not read the original Bundle ID. Enter a Bundle ID to choose a provisioning profile.")
        }
        guard isExecutable(request.engine) else {
            throw SigningFailure(message: "The bundled zsign tool is unavailable.")
        }
        guard request.output.pathExtension.lowercased() == "ipa" else {
            throw SigningFailure(message: "The output filename must end in .ipa.")
        }
        guard try hasZipHeader(request.ipa) else {
            throw SigningFailure(message: "The selected IPA is not a ZIP archive.")
        }

        cleanStaleScratch(in: files.temporaryDirectory)
        let scratch = try temporaryDirectory(in: files.temporaryDirectory)
        defer { try? files.removeItem(at: scratch) }
        let certificateURL = scratch.appendingPathComponent("certificate.p12")
        let profiles = try request.credentials.stageProfiles(for: finalBundleID, in: scratch)
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard files.createFile(atPath: certificateURL.path, contents: certificate.contents, attributes: permissions) else {
            throw SigningFailure(message: "Could not prepare the signing credentials.")
        }

        // Keep the staged archive on the destination volume for an atomic rename.
        let destination = request.output.deletingLastPathComponent()
        cleanStaleScratch(in: destination)
        let staging = try temporaryDirectory(in: destination)
        defer { try? files.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("signed.ipa")
        let replacing = files.fileExists(atPath: request.output.path)

        let process = Process()
        let pipe = Pipe()
        let passwordPipe = Pipe()
        let writer = passwordPipe.fileHandleForWriting
        defer { try? writer.close() }
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw SigningFailure(message: "Could not open the password channel for zsign.")
        }
        process.executableURL = request.engine
        var arguments = ["--password-stdin", "-k", certificateURL.path,
                         "-t", scratch.path, "-o", archive.path, "-z", "6"]
        if request.removeUnsupportedAppGroups { arguments.append("--remove-unsupported-app-groups") }
        for profile in profiles { arguments += ["-m", profile.path] }
        if let bundleID = request.bundleID {
            arguments += ["-b", bundleID.value]
        }
        process.arguments = arguments + [request.ipa.path]
        process.currentDirectoryURL = scratch
        process.standardInput = passwordPipe
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            let cause = error as NSError
            throw SigningFailure(message: "Could not launch zsign. (\(cause.domain) \(cause.code))")
        }
        defer { try? pipe.fileHandleForReading.close() }
        let password = request.credentials.password
        let gavePassword: Bool
        do {
            try writer.write(contentsOf: Data(password.utf8))
            gavePassword = true
        } catch {
            gavePassword = false
        }
        try? writer.close()

        // Drain the pipe before waiting to avoid blocking zsign on a full pipe.
        let limit = 32_768
        var output = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            output.append(chunk)
            if output.count > limit {
                output.removeFirst(output.count - limit)
            }
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let diagnostics = String(decoding: output, as: UTF8.self)
                .replacingOccurrences(of: "\u{001B}\\[[0-9;]*m", with: "", options: .regularExpression)
            throw SigningFailure(message: failureMessage(diagnostics, status: process.terminationStatus))
        }
        guard gavePassword else {
            throw SigningFailure(message: "Could not pass the password to zsign.")
        }
        guard (try? hasZipHeader(archive)) == true else {
            throw SigningFailure(message: "zsign did not create a signed IPA.")
        }
        let result = replacing ? rename(archive.path, request.output.path)
            : renamex_np(archive.path, request.output.path, UInt32(RENAME_EXCL))
        if result != 0 {
            throw SigningFailure(message: "Could not save the IPA to the chosen destination. (System error \(errno))")
        }
    }

    private static func failureMessage(_ log: String, status: Int32) -> String {
        for marker in ["WetSignMissingProfile: ", "WetSignAppGroups: "] {
            if let range = log.range(of: marker, options: .backwards),
               let id = log[range.upperBound...].split(whereSeparator: \.isNewline).first {
                return (marker == "WetSignMissingProfile: " ? ProfileError.missing(String(id)) : ProfileError.groups(String(id))).message
            }
        }
        if log.localizedCaseInsensitiveContains("load p12") {
            return "Could not open the certificate. Check the file and password."
        }
        if log.localizedCaseInsensitiveContains("find teamid") || log.localizedCaseInsensitiveContains("find provision") {
            return "Could not read the provisioning profile. Choose a valid .mobileprovision file."
        }
        if log.localizedCaseInsensitiveContains("unzip failed") {
            return "Could not extract the IPA. Check that the archive is intact."
        }
        if log.localizedCaseInsensitiveContains("unknown issuer hash") {
            return "zsign could not find the issuer certificate. Export the .p12 with its certificate chain."
        }
        return "Could not sign the IPA. zsign exited with code \(status)."
    }

    private static func sameFile(_ left: URL, _ right: URL) -> Bool {
        let left = left.resolvingSymlinksInPath().standardizedFileURL
        let right = right.resolvingSymlinksInPath().standardizedFileURL
        if left.path == right.path { return true }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let leftID = try? left.resourceValues(forKeys: keys).fileResourceIdentifier as? NSObject,
              let rightID = try? right.resourceValues(forKeys: keys).fileResourceIdentifier as? NSObject else { return false }
        return leftID == rightID
    }

    /// A run killed mid-signing (force-quit, crash) cannot execute its defer
    /// cleanup, leaving the extracted IPA in a .wet-sign-* folder. Sweep
    /// leftovers older than a day before a new run; the age bound keeps a
    /// concurrent signing instance's folder safe.
    private static func cleanStaleScratch(in parent: URL) {
        let files = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        guard let entries = try? files.contentsOfDirectory(at: parent,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(".wet-sign-") {
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            try? files.removeItem(at: entry)
        }
    }

    private static func temporaryDirectory(in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(".wet-sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    private static func hasZipHeader(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: 4) == Data([0x50, 0x4b, 0x03, 0x04])
    }
}
