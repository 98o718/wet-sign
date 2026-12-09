import AppKit
import Foundation

struct ShareFailure: LocalizedError {
    var message: String

    var errorDescription: String? { message }
}

/// Publishes a signed IPA as a temporary install link shown in the signed IPA plaque.
/// Uses the configured link server when available, otherwise a bundled cloudflared
/// tunnel (named when configured, quick otherwise).
@MainActor
final class InstallLinkShare: ObservableObject {
    enum Phase: Equatable {
        case idle
        case starting
        case live(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var detail: String?

    private struct Running: @unchecked Sendable {
        let process: Process
        let server: ShareServer
    }

    private var server: ShareServer?
    private var tunnel: Process?
    private var outputPipe: Pipe?
    private var session: UUID?
    private var handshake: URL?
    private var namedBase: URL?
    private var log = ""
    private var operation: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var serverClient: LinkServerClient?
    private var serverLinkID: String?
    private nonisolated(unsafe) var running: Running?
    private nonisolated(unsafe) var terminationObserver: NSObjectProtocol?

    init() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.emergencyStop()
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    func start(ipa: URL) {
        switch phase {
        case .idle, .failed: break
        case .starting, .live: return
        }
        let id = UUID()
        session = id
        handshake = nil
        namedBase = nil
        log = ""
        detail = nil
        phase = .starting
        if let base = LinkServerSettings.serverURL, let token = LinkServerSettings.uploadToken, !token.isEmpty {
            startServerUpload(ipa: ipa, base: base, token: token, id: id)
        } else {
            startTunnel(ipa: ipa, id: id)
        }
    }

    func stop() {
        session = nil
        operation?.cancel()
        operation = nil
        removeServerLink()
        teardown()
        phase = .idle
        detail = nil
    }

    func clearFailure() {
        if case .failed = phase { phase = .idle }
    }

    /// Kills the tunnel and server without touching published state, for app termination.
    nonisolated func emergencyStop() {
        running?.process.terminate()
        running?.server.stop()
    }

    private func startServerUpload(ipa: URL, base: URL, token: String, id: UUID) {
        let client = LinkServerClient(base: base, token: token)
        serverClient = client
        operation = Task { [weak self] in
            guard let self else { return }
            let (metadata, icon) = await Task.detached(priority: .userInitiated) {
                (IPAInfo.metadata(at: ipa), IPAInfo.read(at: ipa).icon)
            }.value
            guard self.session == id else { return }
            guard let metadata else {
                self.fail(id, message: "Could not read app information from the signed IPA.")
                return
            }
            self.detail = "Uploading…"
            do {
                let url = try await client.upload(
                    file: ipa, metadata: metadata,
                    linkID: { link in
                        Task { @MainActor in
                            guard self.session == id else { return }
                            self.serverLinkID = link
                        }
                    },
                    progress: { fraction in
                        Task { @MainActor in
                            guard self.session == id else { return }
                            self.detail = "Uploading… \(Int(fraction * 100))%"
                        }
                    }
                )
                guard self.session == id else { return }
                if let icon {
                    try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
                }
                guard self.session == id else { return }
                self.phase = .live(url)
                self.detail = nil
            } catch is CancellationError {
                // stop() already reset the state.
            } catch {
                guard self.session == id else { return }
                let message = (error as? LinkServerError)?.message ?? error.localizedDescription
                self.fail(id, message: message)
            }
        }
    }

    private func startTunnel(ipa: URL, id: UUID) {
        operation = Task { [weak self] in
            guard let self else { return }
            let (metadata, icon) = await Task.detached(priority: .userInitiated) {
                (IPAInfo.metadata(at: ipa), IPAInfo.read(at: ipa).icon)
            }.value
            guard self.session == id else { return }
            guard let metadata else {
                self.fail(id, message: "Could not read app information from the signed IPA.")
                return
            }
            guard let engine = Bundle.main.url(forAuxiliaryExecutable: "cloudflared"),
                  FileManager.default.isExecutableFile(atPath: engine.path) else {
                self.fail(id, message: "The bundled tunnel tool is unavailable. Open the assembled Wet Sign.app bundle.")
                return
            }
            do {
                let namedHost = LinkServerSettings.tunnelHostname
                let namedToken = LinkServerSettings.tunnelToken
                let named = namedHost.flatMap { host in
                    namedToken.flatMap { token in
                        token.isEmpty ? nil : URL(string: "https://\(host)").map { (base: $0, token: token) }
                    }
                }
                // A named tunnel's dashboard ingress points at a fixed local port.
                let server = try ShareServer(file: ipa, metadata: metadata, port: named == nil ? nil : 8765, icon: icon)
                let local = try await server.start()
                guard self.session == id else {
                    server.stop()
                    return
                }
                self.server = server
                if let named {
                    self.namedBase = named.base
                    try self.launchTunnel(engine: engine, local: local, server: server, id: id, token: named.token)
                } else {
                    try self.launchTunnel(engine: engine, local: local, server: server, id: id, token: nil)
                }
            } catch {
                let message = (error as? ShareFailure)?.message ?? "Could not start the local install server."
                self.fail(id, message: message)
            }
        }
    }

    private func launchTunnel(engine: URL, local: URL, server: ShareServer, id: UUID, token: String?) throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = engine
        process.arguments = token.map { ["tunnel", "--no-autoupdate", "run", "--token", $0] }
            ?? ["tunnel", "--no-autoupdate", "--url", local.absoluteString]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor [weak self] in
                self?.consume(data, id: id)
            }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tunnelEnded(id)
            }
        }
        do {
            try process.run()
        } catch {
            reader.readabilityHandler = nil
            throw ShareFailure(message: "Could not launch the tunnel tool.")
        }
        tunnel = process
        outputPipe = pipe
        running = Running(process: process, server: server)
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(150))
            guard !Task.isCancelled else { return }
            self?.timedOut(id)
        }
    }

    private func consume(_ data: Data, id: UUID) {
        guard session == id else { return }
        log.append(String(decoding: data, as: UTF8.self))
        if log.count > 64 * 1024 { log.removeFirst(log.count - 64 * 1024) }
        // The tunnel hostname only resolves once the connection is registered and its DNS
        // record propagates. Looking it up too early caches NXDOMAIN for a minute, so wait
        // for registration plus a grace period before the first reachability check.
        guard phase == .starting, handshake == nil, log.contains("Registered tunnel connection") else { return }
        let base: URL
        if let namedBase {
            base = namedBase
        } else {
            guard let match = log.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression),
                  let quick = URL(string: String(log[match])) else { return }
            base = quick
        }
        guard let server else { return }
        server.setPublicBase(base)
        let page = base.appendingPathComponent("i").appendingPathComponent(server.token)
        handshake = page
        let grace: Duration = namedBase == nil ? .seconds(12) : .seconds(2)
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, self.session == id else { return }
            let reachable = await Self.verify(page)
            guard self.session == id else { return }
            if reachable {
                self.timeoutTask?.cancel()
                self.timeoutTask = nil
                self.phase = .live(page)
            } else {
                self.fail(id, message: "The tunnel did not become reachable. Check your internet connection and try again.")
            }
        }
    }

    private static func verify(_ url: URL) async -> Bool {
        let deadline = Date().addingTimeInterval(100)
        var first = true
        while Date() < deadline {
            if !first { try? await Task.sleep(for: .seconds(5)) }
            first = false
            let request = URLRequest(url: url, timeoutInterval: 8)
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, http.statusCode == 200 {
                return true
            }
        }
        return false
    }

    private func tunnelEnded(_ id: UUID) {
        guard session == id else { return }
        switch phase {
        case .starting, .live:
            fail(id, message: "The install link stopped unexpectedly. Share again to create a new one.")
        case .idle, .failed:
            teardown()
        }
    }

    private func timedOut(_ id: UUID) {
        guard session == id, phase == .starting else { return }
        fail(id, message: "The tunnel took too long to start. Check your internet connection and try again.")
    }

    private func fail(_ id: UUID, message: String) {
        guard session == id else { return }
        session = nil
        operation?.cancel()
        operation = nil
        removeServerLink()
        teardown()
        phase = .failed(message)
        detail = nil
    }

    private func removeServerLink() {
        if let linkID = serverLinkID, let client = serverClient {
            Task.detached { try? await client.delete(id: linkID) }
        }
        serverLinkID = nil
        serverClient = nil
    }

    private func teardown() {
        timeoutTask?.cancel()
        timeoutTask = nil
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        outputPipe = nil
        tunnel?.terminate()
        tunnel = nil
        server?.stop()
        server = nil
        running = nil
        handshake = nil
        namedBase = nil
        log = ""
    }
}
