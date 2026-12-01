import Foundation

enum IPAInfo {
    static func bundleID(at ipa: URL) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // In unzip, * can span directories. Exclude nested bundles such as extensions and watch apps.
        process.arguments = ["-p", ipa.path, "Payload/*.app/Info.plist", "-x", "Payload/*/*/Info.plist"]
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
            let limit = 4 * 1024 * 1024
            var data = Data()
            while let chunk = try reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { return nil }
                data.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }
            return bundleID
        } catch {
            return nil
        }
    }
}
