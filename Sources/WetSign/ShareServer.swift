import AppKit
import Foundation
import Network

/// Serves the signed IPA, its install manifest, and an install page on loopback.
/// A cloudflared quick tunnel exposes these routes over HTTPS for remote installation.
final class ShareServer: @unchecked Sendable {
    let token = UUID().uuidString.lowercased()
    private let listener: NWListener
    private let queue = DispatchQueue(label: "wet-sign.share.loopback")
    private let file: URL
    private let length: Int64
    private let metadata: AppMetadata
    private let icon: Data?
    private var publicBase: URL?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(file: URL, metadata: AppMetadata, port: UInt16? = nil, icon: Data? = nil) throws {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw ShareFailure(message: "The signed IPA is missing or empty.") }
        let parameters = NWParameters.tcp
        let endpointPort = port.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
        listener = try NWListener(using: parameters)
        self.file = file
        length = Int64(size)
        self.metadata = metadata
        self.icon = icon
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
                          let url = URL(string: "http://127.0.0.1:\(port.rawValue)") else {
                        continuation.resume(throwing: ShareFailure(message: "Could not start the local install server."))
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

    func setPublicBase(_ base: URL) {
        queue.async { self.publicBase = base }
    }

    func stop() {
        listener.cancel()
        queue.async { [self] in
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
    }

    var pagePath: String { "/i/\(token)" }

    private func accept(_ connection: NWConnection) {
        guard case .hostPort(let host, _) = connection.endpoint, host == "127.0.0.1", connections.count < 16 else {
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
        guard request.count == 3, request[0] == "GET" || request[0] == "HEAD" else {
            sendHeader("404 Not Found", count: 0, on: connection) { connection.cancel() }
            return
        }
        let head = request[0] == "HEAD"
        let path = String(request[1])
        if path == pagePath, let page = installPage() {
            sendDocument(page, type: "text/html; charset=utf-8", head: head, on: connection)
            return
        }
        if path == "/m/\(token)", let manifest = installManifest() {
            sendDocument(manifest, type: "application/xml; charset=utf-8", head: head, on: connection)
            return
        }
        if path == "/q/\(token)", let qr = qrCode() {
            sendDocument(qr, type: "image/png", head: head, on: connection)
            return
        }
        if path == "/icon/\(token)", let icon {
            sendDocument(icon, type: "image/png", head: head, on: connection)
            return
        }
        guard path == "/f/\(token)" else {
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
        if head {
            sendHeader(status, count: count, details: details, on: connection) { connection.cancel() }
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            sendHeader("404 Not Found", count: 0, on: connection) { connection.cancel() }
            return
        }
        do { try handle.seek(toOffset: UInt64(range.lowerBound)) } catch {
            try? handle.close()
            connection.cancel()
            return
        }
        sendHeader(status, count: count, details: details, on: connection) { [weak self] in
            self?.sendChunks(handle, remaining: count, on: connection)
        }
    }

    private func sendDocument(_ data: Data, type: String, head: Bool, on connection: NWConnection) {
        sendHeader("200 OK", count: Int64(data.count), details: "Cache-Control: no-store\r\n", type: type,
                   on: connection) {
            if head {
                connection.cancel()
            } else {
                connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func installPage() -> Data? {
        guard let base = publicBase else { return nil }
        let manifest = base.appendingPathComponent("m").appendingPathComponent(token)
        guard let handoff = Self.installerURL(manifest: manifest) else { return nil }
        let name = Self.escape(metadata.name)
        let version = Self.escape(metadata.version)
        let link = Self.escape(handoff.absoluteString)
        return Data("""
            <!doctype html><html lang="en"><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="robots" content="noindex">
            <title>Install \(name)</title>
            <style>
            body{font:17px -apple-system,system-ui,sans-serif;background:#F3F5F9;color:#182338;margin:0;\
            display:grid;min-height:100vh;place-items:center}
            main{text-align:center;padding:32px 24px;max-width:440px}
            h1{font-size:24px;margin:0 0 6px}
            .version{color:#526078;margin:0 0 26px;font-size:15px}
            .install{display:inline-block;background:#1F408F;color:#fff;text-decoration:none;font-weight:600;\
            padding:14px 36px;border-radius:999px}
            .qr{margin-top:28px;border-radius:12px;image-rendering:pixelated}
            .icon{width:84px;height:84px;border-radius:19px;margin-bottom:14px}
            .scan{color:#526078;font-size:13px;margin:10px 0 0}
            .note{color:#526078;font-size:13px;margin-top:24px;line-height:1.5}
            </style>
            <main>\(icon == nil ? "" : "<img class=\"icon\" src=\"/icon/\(token)\" alt=\"\">")<h1>\(name)</h1><p class="version">Version \(version)</p>
            <a class="install" href="\(link)">Install</a>
            <br><img class="qr" src="/q/\(token)" width="164" height="164" alt="QR code linking to this install page">
            <p class="scan">Scan to open this page on your iPhone</p>
            <p class="note">This temporary link works while the sender's Mac is online. Installation requires \
            a device registered in the app's provisioning profile.</p></main></html>
            """.utf8)
    }

    private func qrCode() -> Data? {
        guard let base = publicBase else { return nil }
        let page = base.appendingPathComponent("i").appendingPathComponent(token)
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(page.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8)).samplingNearest()
        return NSBitmapImageRep(ciImage: scaled).representation(using: .png, properties: [:])
    }

    private func installManifest() -> Data? {
        guard let base = publicBase else { return nil }
        let ipaURL = base.appendingPathComponent("f").appendingPathComponent(token)
        let plist: [String: Any] = ["items": [
            [
                "assets": [["kind": "software-package", "url": ipaURL.absoluteString]],
                "metadata": [
                    "bundle-identifier": metadata.bundleID,
                    "bundle-version": metadata.version,
                    "kind": "software",
                    "title": metadata.name,
                ],
            ],
        ]]
        return try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    static func installerURL(manifest: URL) -> URL? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = manifest.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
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

    private func sendChunks(_ handle: FileHandle, remaining: Int64, on connection: NWConnection) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            return
        }
        guard let chunk = try? handle.read(upToCount: Int(min(remaining, 256 * 1024))), !chunk.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error == nil {
                self?.sendChunks(handle, remaining: remaining - Int64(chunk.count), on: connection)
            } else {
                try? handle.close()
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
