import Foundation
import Network

final class LocalIPA: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "wet-sign.install.loopback")
    private let file: URL
    private let length: Int64
    private let path = "/\(UUID().uuidString)/app.ipa"
    private let delivered: @Sendable () -> Void
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var fallbackLink: URL?
    private var sentBytes = IndexSet()

    init(file: URL, delivered: @escaping @Sendable () -> Void) throws {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw MobileFailure(message: "The signed IPA is missing or empty.") }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.file = file
        length = Int64(size)
        self.delivered = delivered
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    guard let port = self.listener.port,
                          let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(self.path)") else {
                        continuation.resume(throwing: MobileFailure(message: "Could not start the local install server."))
                        return
                    }
                    continuation.resume(returning: url)
                case .failed(let error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                case .cancelled:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        queue.async { [self] in
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
    }

    func fallbackPage(source: URL, handoff: URL) async -> URL {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                fallbackLink = handoff
                continuation.resume(returning: source.appendingPathComponent("install"))
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard case .hostPort(let host, _) = connection.endpoint, host == "127.0.0.1", connections.count < 8 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections.removeValue(forKey: id)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(connection, header: Data())
    }

    private func receive(_ connection: NWConnection, header: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self, error == nil, let data, header.count + data.count <= 8192 else {
                connection.cancel()
                return
            }
            let bytes = header + data
            if let end = bytes.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(to: String(decoding: bytes[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if !complete {
                self.receive(connection, header: bytes)
            } else {
                connection.cancel()
            }
        }
    }

    private func respond(to header: String, on connection: NWConnection) {
        let lines = header.components(separatedBy: "\r\n")
        let request = (lines.first ?? "").split(separator: " ")
        if request.count == 3, request[0] == "GET", request[1] == path + "/install", let fallbackLink {
            let link = fallbackLink.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
            let html = Data("""
                <!doctype html><html lang="en"><meta charset="utf-8">
                <meta name="viewport" content="width=device-width, initial-scale=1"><title>Install IPA</title>
                <main style="font: 18px system-ui; padding: 24px"><h1>Install IPA</h1>
                <a href="\(link)">Open the iOS installer</a></main></html>
                """.utf8)
            sendHeader("200 OK", count: Int64(html.count), type: "text/html; charset=utf-8", on: connection) {
                connection.send(content: html, completion: .contentProcessed { _ in connection.cancel() })
            }
            return
        }
        guard request.count == 3, request[1] == path, request[0] == "GET" || request[0] == "HEAD" else {
            sendHeader("404 Not Found", count: 0, on: connection) { connection.cancel() }
            return
        }
        let rangeHeader = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }
        let requested = rangeHeader.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        guard let range = Self.byteRange(requested, length: length) else {
            sendHeader("416 Range Not Satisfiable", count: 0, details: "Content-Range: bytes */\(length)\r\n",
                       on: connection) { connection.cancel() }
            return
        }
        let count = range.upperBound - range.lowerBound
        let status = requested == nil ? "200 OK" : "206 Partial Content"
        let details = requested == nil ? "" : "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(length)\r\n"
        if request[0] == "HEAD" {
            sendHeader(status, count: count, details: details, on: connection) { connection.cancel() }
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            sendHeader("404 Not Found", count: 0, on: connection) { connection.cancel() }
            return
        }
        do { try handle.seek(toOffset: UInt64(range.lowerBound)) } catch {
            connection.cancel()
            return
        }
        sendHeader(status, count: count, details: details, on: connection) { [weak self] in
            self?.sendChunks(handle, remaining: count, range: range, on: connection)
        }
    }

    private func sendHeader(_ status: String, count: Int64, details: String = "", type: String = "application/octet-stream",
                            on connection: NWConnection,
                            then: @escaping @Sendable () -> Void) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(count)\r\nContent-Type: \(type)\r\n"
            + "Accept-Ranges: bytes\r\nConnection: close\r\n\(details)\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { error in
            if error == nil { then() } else { connection.cancel() }
        })
    }

    private func sendChunks(_ handle: FileHandle, remaining: Int64, range: Range<Int64>, on connection: NWConnection) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            guard sentBytes.count < Int(length) else { return }
            sentBytes.insert(integersIn: Int(range.lowerBound)..<Int(range.upperBound))
            if sentBytes.count == Int(length) { delivered() }
            return
        }
        guard let chunk = try? handle.read(upToCount: Int(min(remaining, 256 * 1024))), !chunk.isEmpty else {
            connection.cancel()
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error == nil {
                self?.sendChunks(handle, remaining: remaining - Int64(chunk.count), range: range, on: connection)
            } else {
                connection.cancel()
            }
        })
    }

    static func byteRange(_ field: String?, length: Int64) -> Range<Int64>? {
        guard length > 0 else { return nil }
        guard let field else { return 0..<length }
        guard field.hasPrefix("bytes=") else { return nil }
        let bounds = field.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty, let suffix = Int64(bounds[1]), suffix > 0 {
            return (length - min(suffix, length))..<length
        }
        guard let lower = Int64(bounds[0]), lower >= 0, lower < length else { return nil }
        if bounds[1].isEmpty { return lower..<length }
        guard let upper = Int64(bounds[1]), upper >= lower else { return nil }
        return lower..<(min(upper, length - 1) + 1)
    }
}

enum InstallManifest {
    static var serviceBase: URL {
        LinkServerSettings.serverURL ?? URL(string: "https://api.palera.in")!
    }

    static func address(ipa: MobileIPA, source: URL) -> URL? {
        guard var components = URLComponents(url: serviceBase.appendingPathComponent("genPlist"),
                                             resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "bundleid", value: ipa.bundleID),
            URLQueryItem(name: "name", value: ipa.name),
            URLQueryItem(name: "version", value: ipa.version),
            URLQueryItem(name: "fetchurl", value: source.absoluteString),
        ]
        return components.url
    }

    static func installerURL(manifest: URL) -> URL? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = manifest.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }

    static func matches(_ data: Data, ipa: MobileIPA, source: URL) -> Bool {
        guard data.count <= 64 * 1024,
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let items = plist["items"] as? [[String: Any]], items.count == 1,
              let metadata = items[0]["metadata"] as? [String: String],
              let assets = items[0]["assets"] as? [[String: String]], assets.count == 1 else { return false }
        return metadata["bundle-identifier"] == ipa.bundleID && metadata["bundle-version"] == ipa.version &&
            metadata["kind"] == "software" && assets[0]["kind"] == "software-package" && assets[0]["url"] == source.absoluteString
    }
}
