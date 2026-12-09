import AppKit
import Foundation

enum IPAInfo {
    struct AppInfo: Sendable {
        let bundleID: String?
        let icon: Data?
    }

    static func read(at ipa: URL) -> AppInfo {
        guard let plist = infoPlist(at: ipa) else { return AppInfo(bundleID: nil, icon: nil) }
        let bundleID = (plist["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return AppInfo(bundleID: bundleID, icon: icon(at: ipa, plist: plist))
    }

    static func metadata(at ipa: URL) -> AppMetadata? {
        guard let plist = infoPlist(at: ipa),
              let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }
        let name = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String) ?? "App"
        let version = (plist["CFBundleShortVersionString"] as? String) ?? (plist["CFBundleVersion"] as? String) ?? "1.0"
        return AppMetadata(bundleID: bundleID, name: name, version: version)
    }

    private static func infoPlist(at ipa: URL) -> [String: Any]? {
        // In unzip, * can span directories. Exclude nested bundles such as extensions and watch apps.
        guard let data = unzip(["-p", ipa.path, "Payload/*.app/Info.plist", "-x", "Payload/*/*/Info.plist"],
                               limit: 4 * 1024 * 1024) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func icon(at ipa: URL, plist: [String: Any]) -> Data? {
        var arguments = ["-Z1", ipa.path]
        arguments += iconNames(plist).map { "Payload/*.app/\($0)*" }
        // Keep only files directly inside the app bundle, not in nested bundles.
        arguments += ["-x", "Payload/*/*/*"]
        guard let listing = unzip(arguments, limit: 1024 * 1024) else { return nil }
        let candidates = String(decoding: listing, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
            .filter { entry in
                let file = (entry as NSString).lastPathComponent
                return file.lowercased().hasSuffix(".png") && !file.contains(where: { "*?[]".contains($0) })
            }
        guard let best = candidates.max(by: { scale($0) < scale($1) }),
              let data = unzip(["-p", ipa.path, best], limit: 4 * 1024 * 1024),
              data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        // Xcode stores icons in Apple's CgBI PNG variant, which browsers cannot decode.
        // Re-encode through ImageIO so uploads and install pages get a standard PNG.
        if let rep = NSBitmapImageRep(data: data),
           let standard = rep.representation(using: .png, properties: [:]) {
            return standard
        }
        return data
    }

    private static func iconNames(_ plist: [String: Any]) -> [String] {
        var names: [String] = []
        func append(_ value: Any?) {
            guard let files = value as? [String] else { return }
            for file in files {
                let name = (file as NSString).lastPathComponent
                if !name.isEmpty, !name.contains(where: { "*?[]\\".contains($0) }), !names.contains(name) {
                    names.append(name)
                }
            }
        }
        if let icons = plist["CFBundleIcons"] as? [String: Any] {
            append((icons["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"])
        }
        append(plist["CFBundleIconFiles"])
        for name in ["AppIcon", "Icon"] where !names.contains(name) { names.append(name) }
        return names
    }

    private static func scale(_ entry: String) -> Int {
        let name = (entry as NSString).lastPathComponent
        if name.contains("@3x") { return 3 }
        if name.contains("@2x") { return 2 }
        return 1
    }

    private static func unzip(_ arguments: [String], limit: Int) -> Data? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let reader = output.fileHandleForReading
        defer { try? reader.close() }
        do {
            try process.run()
            defer {
                if process.isRunning {
                    process.terminate()
                    process.waitUntilExit()
                }
            }
            var data = Data()
            while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { return nil }
                data.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return data
        } catch {
            return nil
        }
    }
}
