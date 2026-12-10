import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

/// Re-encodes icon PNGs into a standard sRGB PNG. Xcode stores icons in Apple's
/// CgBI variant, and naive re-encoders mistag gamma, which washes colors out in browsers.
enum IconNormalize {
    static func standardPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

struct AppMetadata: Sendable {
    let bundleID: String
    let name: String
    let version: String
}

struct LinkServerError: LocalizedError {
    var message: String

    var errorDescription: String? { message }
}

struct ServerApp: Sendable, Identifiable {
    let id: String
    let name: String
    let version: String
    let bundleID: String
    let size: Int
    let created: Date
    let hasIcon: Bool
}

/// A base64 configuration profile for moving server settings between devices.
/// The full profile includes the upload token; the reader profile omits it.
struct LinkConfigProfile: Codable {
    var v: Int = 1
    var server: String?
    var token: String?
    var read: String?
    var prefix: String?
}

enum LinkConfigCodec {
    static func export(includeToken: Bool) -> String? {
        var profile = LinkConfigProfile()
        profile.server = LinkServerSettings.serverURL?.absoluteString
        profile.prefix = UserDefaults.standard.string(forKey: BundleID.prefixPreferenceKey)
        profile.read = LinkServerSettings.readToken
        if includeToken {
            profile.token = LinkServerSettings.uploadToken
        }
        guard let data = try? JSONEncoder().encode(profile) else { return nil }
        return data.base64EncodedString()
    }

    static func apply(_ base64: String) -> Bool {
        let trimmed = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = Data(base64Encoded: trimmed),
              let profile = try? JSONDecoder().decode(LinkConfigProfile.self, from: data),
              profile.v == 1 else { return false }
        if let server = profile.server, !server.isEmpty {
            guard let url = LinkServerSettings.normalized(server) else { return false }
            LinkServerSettings.serverURL = url
        } else {
            LinkServerSettings.serverURL = nil
        }
        LinkServerSettings.setUploadToken(profile.token)
        LinkServerSettings.setReadToken(profile.read)
        if let prefix = profile.prefix {
            UserDefaults.standard.set(prefix, forKey: BundleID.prefixPreferenceKey)
        }
        return true
    }
}

enum LinkServerSettings {
    static let urlKey = "LinkServerURL"
    private static let service = "local.wet.app.links"

    static var serverURL: URL? {
        get { normalized(UserDefaults.standard.string(forKey: urlKey)) }
        set { UserDefaults.standard.set(newValue?.absoluteString ?? "", forKey: urlKey) }
    }

    static var uploadToken: String? { keychainValue(account: "upload-token") }
    static func setUploadToken(_ value: String?) { storeKeychainValue(value, account: "upload-token") }

    static var readToken: String? { keychainValue(account: "read-token") }
    static func setReadToken(_ value: String?) { storeKeychainValue(value, account: "read-token") }

    static func normalized(_ raw: String?) -> URL? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    private static func keychainValue(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func storeKeychainValue(_ value: String?, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Uploads a signed IPA to the Wet Sign link server (Cloudflare Worker + R2)
/// and returns a temporary install link.
struct LinkServerClient: Sendable {
    let base: URL
    let token: String
    var readToken: String = ""

    init(base: URL, token: String, readToken: String? = nil) {
        self.base = base
        self.token = token
        self.readToken = readToken ?? LinkServerSettings.readToken ?? ""
    }

    static let singleShotLimit = 64 * 1024 * 1024
    static let chunkSize = 32 * 1024 * 1024

    private var authHeader: String {
        "Bearer \(token.isEmpty ? readToken : token)"
    }

    private func readQuery(_ url: URL) -> URL {
        guard !readToken.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "t", value: readToken)]
        return components.url ?? url
    }

    func upload(file: URL, metadata: AppMetadata, permanent: Bool = false,
                linkID: @escaping @Sendable (String) -> Void = { _ in },
                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw LinkServerError(message: "The signed IPA is missing or empty.") }
        let multipart = size > Self.singleShotLimit
        var fields: [String: Any] = [
            "name": metadata.name, "version": metadata.version,
            "bundleID": metadata.bundleID, "size": size,
        ]
        if multipart { fields["mode"] = "multipart" }
        if permanent { fields["permanent"] = true }
        let created = try await request("POST", "api/links", json: fields)
        guard let id = created["id"] as? String else {
            throw LinkServerError(message: "The link server returned an unexpected response.")
        }
        linkID(id)
        do {
            if multipart {
                return try await uploadParts(file: file, id: id, size: size, progress: progress)
            }
            let data = try Data(contentsOf: file)
            let done = try await request("PUT", "api/links/\(id)/file", body: data, progress: progress)
            return try Self.linkURL(from: done)
        } catch {
            if !Task.isCancelled { try? await delete(id: id) }
            throw error
        }
    }

    func delete(id: String) async throws {
        _ = try await request("DELETE", "api/links/\(id)")
    }

    func listApps() async throws -> [ServerApp] {
        let response = try await request("GET", "api/apps")
        guard let entries = response["apps"] as? [[String: Any]] else {
            throw LinkServerError(message: "The link server returned an unexpected response.")
        }
        return entries.compactMap { entry in
            guard let id = entry["id"] as? String, let name = entry["name"] as? String,
                  let version = entry["version"] as? String, let bundleID = entry["bundleID"] as? String,
                  let size = entry["size"] as? Int else { return nil }
            let created = (entry["created"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
            return ServerApp(id: id, name: name, version: version, bundleID: bundleID, size: size,
                             created: created, hasIcon: entry["icon"] as? Bool ?? false)
        }
    }

    func uploadIcon(id: String, data: Data) async throws {
        _ = try await request("PUT", "api/links/\(id)/icon", body: data)
    }

    func pageURL(for id: String) -> URL {
        readQuery(base.appendingPathComponent("i").appendingPathComponent(id))
    }

    func manifestURL(for id: String) -> URL {
        readQuery(base.appendingPathComponent("m").appendingPathComponent(id))
    }

    func iconURL(for id: String) -> URL {
        readQuery(base.appendingPathComponent("icon").appendingPathComponent(id))
    }

    func fileURL(for id: String) -> URL {
        readQuery(base.appendingPathComponent("f").appendingPathComponent(id))
    }

    /// Downloads a permanently stored app's IPA to a local file, e.g. to
    /// re-sign it on this device. Authorized through the read token query
    /// item, like the manifest and icon URLs.
    func downloadFile(for id: String, to destination: URL) async throws {
        let request = URLRequest(url: fileURL(for: id), timeoutInterval: 300)
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await URLSession.shared.download(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LinkServerError(message: "Could not reach the link server. \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw LinkServerError(message: "The link server did not respond.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LinkServerError(message: Self.message(for: http.statusCode))
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private func uploadParts(file: URL, id: String, size: Int,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var parts: [[String: Any]] = []
        var sent = 0
        var number = 1
        while sent < size {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty else { break }
            let base = Double(sent) / Double(size)
            let partShare = Double(chunk.count) / Double(size)
            let response = try await request("PUT", "api/links/\(id)/parts/\(number)", body: chunk) { fraction in
                progress(base + fraction * partShare)
            }
            guard let etag = response["etag"] as? String else {
                throw LinkServerError(message: "The link server returned an unexpected response.")
            }
            parts.append(["partNumber": number, "etag": etag])
            sent += chunk.count
            number += 1
        }
        let done = try await request("POST", "api/links/\(id)/complete", json: ["parts": parts])
        return try Self.linkURL(from: done)
    }

    private static func linkURL(from response: [String: Any]) throws -> URL {
        guard let raw = response["url"] as? String, let url = URL(string: raw),
              url.scheme == "https" || url.scheme == "http" else {
            throw LinkServerError(message: "The link server returned an unexpected response.")
        }
        return url
    }

    private func request(_ method: String, _ path: String,
                         json: [String: Any]? = nil, body: Data? = nil,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 300)
        request.httpMethod = method
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let data: Data
        let response: URLResponse
        do {
            if let body, let progress {
                (data, response) = try await Self.send(request, body: body, progress: progress)
            } else {
                if let body { request.httpBody = body }
                (data, response) = try await URLSession.shared.data(for: request)
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LinkServerError(message: "Could not reach the link server. \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw LinkServerError(message: "The link server did not respond.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw LinkServerError(message: (detail?["error"] as? String) ?? Self.message(for: http.statusCode))
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private final class UploadBox: @unchecked Sendable {
        var task: URLSessionUploadTask?
        var observation: NSKeyValueObservation?
    }

    /// Uploads with byte-level progress from the task's Progress object.
    private static func send(_ request: URLRequest, body: Data,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> (Data, URLResponse) {
        let box = UploadBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = URLSession.shared.uploadTask(with: request, from: body) { data, response, error in
                    box.observation?.invalidate()
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let response {
                        continuation.resume(returning: (data ?? Data(), response))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                box.task = task
                box.observation = task.progress.observe(\.fractionCompleted) { value, _ in
                    progress(value.fractionCompleted)
                }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    private static func message(for status: Int) -> String {
        switch status {
        case 401, 403: return "The link server rejected the upload token. Check it in Settings."
        case 413: return "The IPA is too large for the link server."
        case 404, 410: return "The upload link expired on the server. Try again."
        default: return "The link server failed (HTTP \(status)). Try again."
        }
    }
}
