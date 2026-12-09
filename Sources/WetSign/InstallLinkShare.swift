import Foundation

/// Publishes a signed IPA to the permanent Apps library from the macOS plaque.
@MainActor
final class AppsPublish: ObservableObject {
    enum State: Equatable {
        case idle
        case publishing(Double)
        case done(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private var operation: Task<Void, Never>?
    private var client: LinkServerClient?
    private var linkID: String?

    var available: Bool {
        LinkServerSettings.serverURL != nil && !(LinkServerSettings.uploadToken ?? "").isEmpty
    }

    func publish(ipa: URL) {
        if case .publishing = state { return }
        guard let base = LinkServerSettings.serverURL, let token = LinkServerSettings.uploadToken, !token.isEmpty else {
            state = .failed("No link server configured. Add it in Settings → Install link server.")
            return
        }
        state = .publishing(0)
        let client = LinkServerClient(base: base, token: token)
        self.client = client
        operation = Task { [weak self] in
            guard let self else { return }
            let (metadata, icon) = await Task.detached(priority: .userInitiated) {
                (IPAInfo.metadata(at: ipa), IPAInfo.read(at: ipa).icon)
            }.value
            guard let metadata else {
                self.state = .failed("Could not read app information from the signed IPA.")
                return
            }
            do {
                let url = try await client.upload(
                    file: ipa, metadata: metadata, permanent: true,
                    linkID: { link in
                        Task { @MainActor in self.linkID = link }
                    },
                    progress: { fraction in
                        Task { @MainActor in
                            if case .publishing = self.state { self.state = .publishing(fraction) }
                        }
                    }
                )
                if let icon {
                    try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
                }
                // Published successfully: the server owns the app now, nothing to clean up.
                self.linkID = nil
                self.client = nil
                self.operation = nil
                self.state = .done(metadata.name)
                try? await Task.sleep(for: .seconds(4))
                if case .done = self.state { self.state = .idle }
            } catch is CancellationError {
                // cancel() already reset the state.
            } catch {
                self.linkID = nil
                self.client = nil
                self.state = .failed((error as? LinkServerError)?.message ?? error.localizedDescription)
            }
        }
    }

    func cancel() {
        var inFlight = false
        if case .publishing = state { inFlight = true }
        operation?.cancel()
        operation = nil
        // Only an interrupted upload needs server-side cleanup; published apps stay.
        if inFlight, let linkID, let client {
            Task.detached { try? await client.delete(id: linkID) }
        }
        linkID = nil
        client = nil
        state = .idle
    }

    func clearFailure() {
        if case .failed = state { state = .idle }
    }
}

/// Publishes a signed IPA to the configured link server and tracks the temporary
/// install link shown in the signed IPA plaque.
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

    private var session: UUID?
    private var operation: Task<Void, Never>?
    private var client: LinkServerClient?
    private var linkID: String?

    func start(ipa: URL) {
        switch phase {
        case .idle, .failed: break
        case .starting, .live: return
        }
        guard let base = LinkServerSettings.serverURL, let token = LinkServerSettings.uploadToken, !token.isEmpty else {
            phase = .failed("No link server configured. Add it in Settings → Install link server.")
            return
        }
        let id = UUID()
        session = id
        detail = nil
        phase = .starting
        let client = LinkServerClient(base: base, token: token)
        self.client = client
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
                            self.linkID = link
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

    func stop() {
        session = nil
        operation?.cancel()
        operation = nil
        removeLink()
        phase = .idle
        detail = nil
    }

    func clearFailure() {
        if case .failed = phase { phase = .idle }
    }

    private func fail(_ id: UUID, message: String) {
        guard session == id else { return }
        session = nil
        operation?.cancel()
        operation = nil
        removeLink()
        phase = .failed(message)
        detail = nil
    }

    private func removeLink() {
        if let linkID, let client {
            Task.detached { try? await client.delete(id: linkID) }
        }
        linkID = nil
        client = nil
    }
}
