import Foundation
import SwiftUI
import UIKit

@MainActor
final class WetSignModel: ObservableObject {
    @Published var credentials = SigningCredentials()
    @Published var bundleID = ""
    @Published private(set) var ipa: MobileIPA?
    @Published private(set) var result: MobileIPA?
    @Published private(set) var busy: String?
    @Published var error: String?
    @Published private(set) var keychainStatus: String?
    @Published private(set) var installStatus: String?
    @Published private(set) var installing = false
    @Published private(set) var sharing = false
    @Published private(set) var shareProgress: Double?
    @Published private(set) var shareLink: URL?

    private var loaded = false
    private var stored: SigningCredentials?
    private var server: LocalIPA?
    private var operation: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var attempt: UUID?
    private var background: UIBackgroundTaskIdentifier = .invalid
    private var shareOperation: Task<Void, Never>?
    private var shareClient: LinkServerClient?
    private var shareLinkID: String?

    var locked: Bool { busy != nil || installing || sharing }

    func load() async {
        guard !loaded else { return }
        loaded = true
        busy = "Loading…"
        defer { busy = nil }
        do {
            stored = try await Task.detached { try CredentialKeychain.load() }.value
            if let stored { credentials = stored }
        } catch { keychainStatus = error.localizedDescription }
    }

    func importIPA(_ file: URL) async {
        guard !locked else { return }
        busy = "Opening IPA…"
        error = nil
        defer { busy = nil }
        do {
            guard file.pathExtension.lowercased() == "ipa" else { throw MobileFailure(message: "Choose an .ipa file.") }
            let selected = try await Task.detached { try MobileSigning.importIPA(file) }.value
            if let previous = ipa { try? FileManager.default.removeItem(at: previous.url.deletingLastPathComponent()) }
            ipa = selected
            bundleID = selected.bundleID
            result = nil
            installStatus = nil
            stopSharing()
        } catch { self.error = error.localizedDescription }
    }

    func importCredential(_ file: URL, isCertificate: Bool) async {
        guard !locked else { return }
        busy = "Reading file…"
        keychainStatus = nil
        defer { busy = nil }
        do {
            let extensions = isCertificate ? ["p12", "pfx"] : ["mobileprovision"]
            guard extensions.contains(file.pathExtension.lowercased()) else {
                throw MobileFailure(message: isCertificate ? "Choose a .p12 or .pfx file." : "Choose a .mobileprovision file.")
            }
            let value = try await Task.detached { try MobileSigning.credential(file) }.value
            if isCertificate {
                if credentials.certificate?.contents != value.contents { credentials.password = "" }
                credentials.certificate = value
            } else {
                credentials.profile = value
            }
        } catch { keychainStatus = error.localizedDescription }
    }

    func saveSetup() async -> Bool {
        guard !locked, credentials.isComplete else { return false }
        busy = "Saving…"
        defer { busy = nil }
        await remember(credentials)
        return keychainStatus == nil
    }

    func forgetSetup() async {
        guard !locked else { return }
        busy = "Removing…"
        defer { busy = nil }
        do {
            try await Task.detached { try CredentialKeychain.remove() }.value
            stored = nil
            credentials = SigningCredentials()
            keychainStatus = nil
        } catch { keychainStatus = error.localizedDescription }
    }

    private func remember(_ value: SigningCredentials) async {
        do {
            if stored != value {
                try await Task.detached { try CredentialKeychain.save(value) }.value
                stored = value
            }
            keychainStatus = nil
        } catch { keychainStatus = "Could not save the signing setup. \(error.localizedDescription)" }
    }

    func sign() async {
        guard let ipa, !locked, credentials.isComplete else { return }
        busy = "Signing IPA…"
        error = nil
        installStatus = nil
        result = nil
        stopSharing()
        let snapshot = credentials
        let identifier = bundleID
        let prefix = UserDefaults.standard.string(forKey: BundleID.prefixPreferenceKey) ?? ""
        defer { busy = nil }
        do {
            result = try await Task.detached(priority: .userInitiated) {
                try MobileSigning.sign(ipa, credentials: snapshot, bundleID: identifier, prefix: prefix)
            }.value
            await remember(snapshot)
        } catch { self.error = error.localizedDescription }
    }

    func install() {
        guard let result, !locked else { return }
        let id = UUID()
        attempt = id
        installing = true
        installStatus = nil
        error = nil
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            self?.endInstall(id, status: "The install handoff timed out. You can try again.")
        }
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let local = try LocalIPA(file: result.url) { [weak self] in
                    Task { @MainActor in
                        guard let self, self.attempt == id else { return }
                        self.endInstall(id, status: "IPA delivered. Check your Home Screen.")
                    }
                }
                server = local
                let source = try await local.start()
                guard attempt == id else { return }
                guard let manifest = InstallManifest.address(ipa: result, source: source),
                      let handoff = InstallManifest.installerURL(manifest: manifest) else {
                    throw MobileFailure(message: "Could not create the install link.")
                }
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: manifest, timeoutInterval: 15))
                guard attempt == id else { return }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url?.scheme == "https", http.url?.host == InstallManifest.serviceBase.host,
                      InstallManifest.matches(data, ipa: result, source: source) else {
                    throw MobileFailure(message: "The install manifest did not match this IPA. Try again or share the file.")
                }
                background = UIApplication.shared.beginBackgroundTask(withName: "Wet Sign IPA install") { [weak self] in
                    Task { @MainActor in
                        guard let self, self.attempt == id else { return }
                        self.endInstall(id, status: "iOS stopped the background handoff. Open Wet Sign and try again.")
                    }
                }
                installStatus = "Keep Wet Sign open until the transfer finishes."
                let opened = await UIApplication.shared.open(handoff, options: [:])
                if !opened && attempt == id {
                    let page = await local.fallbackPage(source: source, handoff: handoff)
                    guard attempt == id else { return }
                    installStatus = "Open the installer from Safari, then return to Wet Sign."
                    guard await UIApplication.shared.open(page, options: [:]) else {
                        throw MobileFailure(message: "iOS did not open the installer. You can still share the IPA.")
                    }
                }
            } catch {
                guard attempt == id else { return }
                endInstall(id, status: nil)
                self.error = error.localizedDescription
            }
        }
    }

    func stopInstall() {
        if let attempt { endInstall(attempt, status: nil) }
    }

    var canShareLink: Bool {
        LinkServerSettings.serverURL != nil && !(LinkServerSettings.uploadToken ?? "").isEmpty
    }

    func shareViaServer() {
        guard let result, !locked, canShareLink, let base = LinkServerSettings.serverURL,
              let token = LinkServerSettings.uploadToken else { return }
        sharing = true
        shareProgress = 0
        shareLink = nil
        error = nil
        let client = LinkServerClient(base: base, token: token)
        shareClient = client
        let metadata = AppMetadata(bundleID: result.bundleID, name: result.name, version: result.version)
        shareOperation = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await client.upload(
                    file: result.url, metadata: metadata,
                    linkID: { link in
                        Task { @MainActor in self.shareLinkID = link }
                    },
                    progress: { fraction in
                        Task { @MainActor in self.shareProgress = fraction }
                    }
                )
                guard !Task.isCancelled else { return }
                self.shareLink = url
                self.sharing = false
                self.shareProgress = nil
            } catch is CancellationError {
                // stopSharing() already reset the state.
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? LinkServerError)?.message ?? error.localizedDescription
                self.sharing = false
                self.shareProgress = nil
            }
        }
    }

    func stopSharing() {
        shareOperation?.cancel()
        shareOperation = nil
        removeShareLink()
        sharing = false
        shareProgress = nil
    }

    func removeShareLink() {
        if let id = shareLinkID, let client = shareClient {
            Task.detached { try? await client.delete(id: id) }
        } else if let url = shareLink, let base = LinkServerSettings.serverURL,
                  let token = LinkServerSettings.uploadToken {
            let client = LinkServerClient(base: base, token: token)
            let id = url.lastPathComponent
            Task.detached { try? await client.delete(id: id) }
        }
        shareLinkID = nil
        shareLink = nil
    }

    private func endInstall(_ id: UUID, status: String?) {
        guard attempt == id else { return }
        attempt = nil
        operation?.cancel()
        operation = nil
        timeout?.cancel()
        timeout = nil
        server?.stop()
        server = nil
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        installing = false
        installStatus = status
    }
}
