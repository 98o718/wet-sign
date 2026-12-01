import AppKit
import Foundation

struct ShareFailure: LocalizedError {
    var message: String

    var errorDescription: String? { message }
}

/// Publishes a signed IPA through a bundled cloudflared quick tunnel and tracks
/// the temporary install link shown in the signed IPA plaque.
@MainActor
final class InstallLinkShare: ObservableObject {
    enum Phase: Equatable {
        case idle
        case starting
        case live(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    private struct Running: @unchecked Sendable {
        let process: Process
        let server: ShareServer
    }

    private var server: ShareServer?
    private var tunnel: Process?
    private var outputPipe: Pipe?
    private var session: UUID?
    private var handshake: URL?
    private var log = ""
    private var timeoutTask: Task<Void, Never>?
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
        log = ""
        phase = .starting
        Task { [weak self] in
            guard let self else { return }
            let metadata = await Task.detached(priority: .userInitiated) { IPAInfo.metadata(at: ipa) }.value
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
                let server = try ShareServer(file: ipa, metadata: metadata)
                let local = try await server.start()
                guard self.session == id else {
                    server.stop()
                    return
                }
                self.server = server
                try self.launchTunnel(engine: engine, local: local, server: server, id: id)
            } catch {
                let message = (error as? ShareFailure)?.message ?? "Could not start the local install server."
                self.fail(id, message: message)
            }
        }
    }

    func stop() {
        session = nil
        teardown()
        phase = .idle
    }

    func clearFailure() {
        if case .failed = phase { phase = .idle }
    }

    /// Kills the tunnel and server without touching published state, for app termination.
    nonisolated func emergencyStop() {
        running?.process.terminate()
        running?.server.stop()
    }

    private func launchTunnel(engine: URL, local: URL, server: ShareServer, id: UUID) throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = engine
        process.arguments = ["tunnel", "--no-autoupdate", "--url", local.absoluteString]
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
        guard phase == .starting, handshake == nil,
              log.contains("Registered tunnel connection"),
              let match = log.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression),
              let base = URL(string: String(log[match])),
              let server else { return }
        server.setPublicBase(base)
        let page = base.appendingPathComponent("i").appendingPathComponent(server.token)
        handshake = page
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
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
        teardown()
        phase = .failed(message)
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
        log = ""
    }
}
