import Foundation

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
