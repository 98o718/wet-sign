import Foundation
import SwiftUI
import UIKit

/// Transient glass snackbar shown at the bottom of a screen.
struct ViewToast: Identifiable {
    let id = UUID()
    let message: String
    let error: Bool
}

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
    @Published private(set) var publishing = false
    @Published private(set) var publishProgress: Double = 0
    @Published private(set) var toast: ViewToast?

    private var loaded = false
    private var pendingOpenIPA: URL?
    private var stored: SigningCredentials?
    private var server: LocalIPA?
    private var operation: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var attempt: UUID?
    private var background: UIBackgroundTaskIdentifier = .invalid
    private var shareOperation: Task<Void, Never>?
    private var shareClient: LinkServerClient?
    private var shareLinkID: String?
    private var publishOperation: Task<Void, Never>?
    private var publishLinkID: String?

    var locked: Bool { busy != nil || installing || sharing || publishing }

    func showToast(_ message: String, error: Bool = false) {
        toast = ViewToast(message: message, error: error)
    }

    func dismissToast() {
        toast = nil
    }

    func load() async {
        guard !loaded else { return }
        loaded = true
        busy = "Loading…"
        defer { busy = nil }
        // Sweep tmp copies from earlier launches and flatten legacy
        // Signed/ folders; busy blocks imports until this finishes.
        await Task.detached { MobileSigning.cleanupFromPreviousLaunch() }.value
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
            cancelPublish()
        } catch { self.error = error.localizedDescription }
    }

    /// An IPA handed to the app from Files (Open In…). Drained once the
    /// launch cleanup and credential load finish, or the current
    /// operation ends, so the import never races either.
    func openIPA(_ url: URL) {
        guard url.pathExtension.lowercased() == "ipa" else { return }
        pendingOpenIPA = url
        Task { await drainPendingOpenIPA() }
    }

    func drainPendingOpenIPA() async {
        guard loaded, !locked, let pending = pendingOpenIPA else { return }
        pendingOpenIPA = nil
        await importIPA(pending)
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
                try credentials.addProfile(value)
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

    func saveProfiles() async -> Bool {
        guard !locked else { return false }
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
        cancelPublish()
        let snapshot = credentials
        let identifier = bundleID
        let removeGroups = UserDefaults.standard.bool(forKey: SigningPreferences.removeUnsupportedAppGroups)
        let prefix = UserDefaults.standard.string(forKey: BundleID.prefixPreferenceKey) ?? ""
        defer { busy = nil }
        do {
            result = try await Task.detached(priority: .userInitiated) {
                try MobileSigning.sign(ipa, credentials: snapshot, bundleID: identifier, prefix: prefix,
                                       removeUnsupportedAppGroups: removeGroups)
            }.value
            await remember(snapshot)
        } catch { self.error = error.localizedDescription }
    }

    /// Makes a stored signed IPA from the Library the current result, so
    /// the Sign screen can install or share it without re-signing.
    func adoptSignedFile(_ url: URL) async -> Bool {
        guard !locked else { return false }
        do {
            let adopted = try await Task.detached(priority: .userInitiated) { try MobileIPA(url: url) }.value
            guard !locked else { return false }
            ipa = nil
            bundleID = adopted.bundleID
            result = adopted
            installStatus = nil
            stopSharing()
            cancelPublish()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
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
                    throw MobileFailure(message: InstallManifest.serviceBase == nil
                        ? "No link server configured. Add it in Settings → Link server."
                        : "Could not create the install link.")
                }
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: manifest, timeoutInterval: 15))
                guard attempt == id else { return }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url?.scheme == "https", http.url?.host == InstallManifest.serviceBase?.host,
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
                if let icon = result.icon {
                    try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
                }
                guard !Task.isCancelled else { return }
                self.shareLink = url
                self.sharing = false
                self.shareProgress = nil
            } catch is CancellationError {
                // stopSharing() already reset the state.
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast((error as? LinkServerError)?.message ?? error.localizedDescription, error: true)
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

    func publishToApps() {
        guard let result, !locked, canShareLink, let base = LinkServerSettings.serverURL,
              let token = LinkServerSettings.uploadToken else { return }
        publishing = true
        publishProgress = 0
        publishLinkID = nil
        let client = LinkServerClient(base: base, token: token)
        let metadata = AppMetadata(bundleID: result.bundleID, name: result.name, version: result.version)
        let started = Date()
        publishOperation = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await client.upload(
                    file: result.url, metadata: metadata, permanent: true,
                    linkID: { link in
                        Task { @MainActor in self.publishLinkID = link }
                    },
                    progress: { fraction in
                        Task { @MainActor in self.publishProgress = max(self.publishProgress, fraction) }
                    }
                )
                if let icon = result.icon {
                    try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
                }
                guard !Task.isCancelled else { return }
                self.publishProgress = 1
                let elapsed = Date().timeIntervalSince(started)
                if elapsed < 0.6 { try? await Task.sleep(for: .seconds(0.6 - elapsed)) }
                guard !Task.isCancelled else { return }
                self.publishing = false
                self.publishLinkID = nil
                self.showToast("Added to Apps. Open the Apps tab to see it.")
            } catch is CancellationError {
                // cancelPublish() already reset the state.
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast((error as? LinkServerError)?.message ?? error.localizedDescription, error: true)
                self.publishing = false
                self.publishLinkID = nil
            }
        }
    }

    func cancelPublish() {
        publishOperation?.cancel()
        publishOperation = nil
        if let id = publishLinkID, let base = LinkServerSettings.serverURL,
           let token = LinkServerSettings.uploadToken {
            let client = LinkServerClient(base: base, token: token)
            Task.detached { try? await client.delete(id: id) }
        }
        publishLinkID = nil
        publishing = false
        publishProgress = 0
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

@MainActor
final class AppsModel: ObservableObject {
    @Published private(set) var apps: [ServerApp] = []
    @Published private(set) var loading = false
    @Published private(set) var loadError: String?
    @Published private(set) var uploading = false
    @Published private(set) var uploadProgress: Double = 0
    @Published private(set) var uploadName: String?
    @Published private(set) var uploadError: String?
    @Published private(set) var downloadingName: String?
    @Published private(set) var resignError: String?
    @Published private(set) var removeError: String?
    @Published var installStatus: String?

    private var uploadTask: Task<Void, Never>?
    private var uploadLinkID: String?

    var serverURL: URL? { LinkServerSettings.serverURL }
    var isOwner: Bool { serverURL != nil && !(LinkServerSettings.uploadToken ?? "").isEmpty }

    private var client: LinkServerClient? {
        guard let base = serverURL else { return nil }
        return LinkServerClient(base: base, token: LinkServerSettings.uploadToken ?? "")
    }

    func load() async {
        guard let client else {
            apps = []
            loadError = nil
            return
        }
        loading = true
        loadError = nil
        removeError = nil
        defer { loading = false }
        do {
            apps = try await client.listApps()
        } catch {
            loadError = (error as? LinkServerError)?.message ?? error.localizedDescription
        }
    }

    func upload(_ source: URL) async {
        guard let base = serverURL, let token = LinkServerSettings.uploadToken, !token.isEmpty else { return }
        uploading = true
        uploadProgress = 0
        uploadName = nil
        uploadError = nil
        uploadLinkID = nil
        let started = Date()
        defer {
            uploading = false
            uploadName = nil
            uploadLinkID = nil
        }
        do {
            let ipa = try await Task.detached(priority: .userInitiated) { try MobileSigning.importIPA(source) }.value
            defer { try? FileManager.default.removeItem(at: ipa.url.deletingLastPathComponent()) }
            uploadName = ipa.name
            let client = LinkServerClient(base: base, token: token)
            let metadata = AppMetadata(bundleID: ipa.bundleID, name: ipa.name, version: ipa.version)
            let url = try await client.upload(
                file: ipa.url, metadata: metadata, permanent: true,
                linkID: { [weak self] link in
                    Task { @MainActor in self?.uploadLinkID = link }
                },
                progress: { [weak self] fraction in
                    Task { @MainActor in
                        guard let self else { return }
                        self.uploadProgress = max(self.uploadProgress, fraction)
                    }
                }
            )
            if let icon = ipa.icon {
                try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
            }
            // Small files upload almost instantly; hold the finished bar briefly so it reads as progress.
            uploadProgress = 1
            let elapsed = Date().timeIntervalSince(started)
            if elapsed < 0.6 { try? await Task.sleep(for: .seconds(0.6 - elapsed)) }
            await load()
        } catch is CancellationError {
            // cancelUpload() already reset the state.
        } catch {
            uploadError = (error as? LinkServerError)?.message ?? error.localizedDescription
        }
    }

    func cancelUpload() {
        uploadTask?.cancel()
        uploadTask = nil
        if let id = uploadLinkID, let base = serverURL, let token = LinkServerSettings.uploadToken {
            let client = LinkServerClient(base: base, token: token)
            Task.detached { try? await client.delete(id: id) }
        }
        uploadLinkID = nil
        uploading = false
        uploadProgress = 0
        uploadName = nil
    }

    func startUpload(_ source: URL) {
        guard !uploading else { return }
        uploadTask = Task { [weak self] in
            await self?.upload(source)
        }
    }

    /// Downloads a stored app's IPA to a temporary local file so the
    /// Sign screen can import and re-sign it. The caller owns the file
    /// and removes its folder once the import copy is made.
    func downloadForResign(_ app: ServerApp) async -> URL? {
        guard let client, downloadingName == nil else { return nil }
        downloadingName = app.name
        resignError = nil
        defer { downloadingName = nil }
        do {
            let folder = try MobileSigning.temporaryFolder()
            let local = folder.appendingPathComponent("\(app.id).ipa")
            try await client.downloadFile(for: app.id, to: local)
            return local
        } catch is CancellationError {
            return nil
        } catch {
            resignError = error.localizedDescription
            return nil
        }
    }

    func remove(_ app: ServerApp) {
        guard let client, isOwner, let index = apps.firstIndex(where: { $0.id == app.id }) else { return }
        // Optimistic removal: the row disappears immediately; restore it if the server rejects.
        withAnimation(.easeOut(duration: 0.2)) {
            apps.remove(at: index)
        }
        removeError = nil
        Task { [weak self] in
            do {
                try await client.delete(id: app.id)
            } catch {
                guard let self else { return }
                if !self.apps.contains(where: { $0.id == app.id }) {
                    self.apps.append(app)
                    self.apps.sort { $0.created > $1.created }
                }
                self.removeError = (error as? LinkServerError)?.message ?? error.localizedDescription
            }
        }
    }

    func install(_ app: ServerApp) {
        guard let client else { return }
        installStatus = nil
        guard let handoff = InstallManifest.installerURL(manifest: client.manifestURL(for: app.id)) else { return }
        UIApplication.shared.open(handoff) { [weak self] opened in
            Task { @MainActor in
                if !opened {
                    self?.installStatus = "iOS did not open the installer. Share the link and open it in Safari."
                }
            }
        }
    }

    func pageURL(_ app: ServerApp) -> URL? {
        client?.pageURL(for: app.id)
    }

    func iconURL(_ app: ServerApp) -> URL? {
        guard app.hasIcon else { return nil }
        return client?.iconURL(for: app.id)
    }
}

/// Signed IPAs stored on this device (Documents/Signed), listed in the
/// Library tab for manual cleanup.
@MainActor
final class LibraryModel: ObservableObject {
    /// A temporary install link created from a Library item, with controls
    /// shown in its row until stopped.
    struct LiveLink {
        let itemURL: URL
        let url: URL
    }

    @Published private(set) var items: [StoredSignedIPA] = []
    @Published private(set) var loading = false
    @Published private(set) var toast: ViewToast?
    @Published private(set) var publishing: StoredSignedIPA?
    @Published private(set) var publishProgress: Double = 0
    @Published private(set) var sharing: StoredSignedIPA?
    @Published private(set) var shareProgress: Double = 0
    @Published private(set) var liveLink: LiveLink?

    private var publishTask: Task<Void, Never>?
    private var publishLinkID: String?
    private var shareTask: Task<Void, Never>?
    private var shareLinkID: String?
    private var shareClient: LinkServerClient?

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var canPublish: Bool {
        LinkServerSettings.serverURL != nil && !(LinkServerSettings.uploadToken ?? "").isEmpty
    }
    var canShareLink: Bool { canPublish }

    func showToast(_ message: String, error: Bool = false) {
        toast = ViewToast(message: message, error: error)
    }

    func dismissToast() {
        toast = nil
    }

    func load() async {
        loading = true
        defer { loading = false }
        items = await Task.detached(priority: .userInitiated) { MobileSigning.storedSignedIPAs() }.value
    }

    func remove(_ item: StoredSignedIPA) {
        if liveLink?.itemURL == item.url { retireLiveLink(notify: false) }
        do {
            try MobileSigning.deleteStoredSignedIPA(at: item.url)
            items.removeAll { $0.url == item.url }
        } catch {
            showToast("Could not delete \(item.name). \(error.localizedDescription)", error: true)
        }
    }

    func removeAll() async {
        guard publishing == nil, sharing == nil else { return }
        retireLiveLink(notify: false)
        let urls = items.map(\.url)
        do {
            for url in urls { try MobileSigning.deleteStoredSignedIPA(at: url) }
            items = []
        } catch {
            items = await Task.detached(priority: .userInitiated) { MobileSigning.storedSignedIPAs() }.value
            showToast("Could not delete all signed IPAs. \(error.localizedDescription)", error: true)
        }
    }

    func publish(_ item: StoredSignedIPA) {
        guard publishing == nil, sharing == nil, let base = LinkServerSettings.serverURL,
              let token = LinkServerSettings.uploadToken, !token.isEmpty else { return }
        guard let bundleID = item.bundleID, !bundleID.isEmpty else {
            showToast("Could not read app information from \(item.url.lastPathComponent).", error: true)
            return
        }
        publishing = item
        publishProgress = 0
        publishLinkID = nil
        let client = LinkServerClient(base: base, token: token)
        let metadata = AppMetadata(bundleID: bundleID, name: item.name, version: item.version ?? "1")
        let started = Date()
        publishTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await client.upload(
                    file: item.url, metadata: metadata, permanent: true,
                    linkID: { link in
                        Task { @MainActor in self.publishLinkID = link }
                    },
                    progress: { fraction in
                        Task { @MainActor in self.publishProgress = max(self.publishProgress, fraction) }
                    }
                )
                if let icon = item.icon {
                    try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
                }
                guard !Task.isCancelled else { return }
                self.publishProgress = 1
                let elapsed = Date().timeIntervalSince(started)
                if elapsed < 0.6 { try? await Task.sleep(for: .seconds(0.6 - elapsed)) }
                guard !Task.isCancelled else { return }
                self.publishing = nil
                self.publishTask = nil
                self.publishLinkID = nil
                self.showToast("Added to Apps. Open the Apps tab to see it.")
            } catch is CancellationError {
                // cancelPublish() already reset the state.
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast((error as? LinkServerError)?.message ?? error.localizedDescription, error: true)
                self.publishing = nil
                self.publishTask = nil
                self.publishLinkID = nil
            }
        }
    }

    func cancelPublish() {
        publishTask?.cancel()
        publishTask = nil
        if let id = publishLinkID, let base = LinkServerSettings.serverURL,
           let token = LinkServerSettings.uploadToken {
            let client = LinkServerClient(base: base, token: token)
            Task.detached { try? await client.delete(id: id) }
        }
        publishLinkID = nil
        publishing = nil
        publishProgress = 0
    }

    /// Uploads to the link server as a temporary (24h) install link. On
    /// success the link stays live in the item's row (liveLink) with copy /
    /// send / stop controls, until stopped or replaced by a new share.
    func share(_ item: StoredSignedIPA) {
        guard sharing == nil, publishing == nil, let base = LinkServerSettings.serverURL,
              let token = LinkServerSettings.uploadToken, !token.isEmpty else { return }
        guard let bundleID = item.bundleID, !bundleID.isEmpty else {
            showToast("Could not read app information from \(item.url.lastPathComponent).", error: true)
            return
        }
        retireLiveLink(notify: false)
        sharing = item
        shareProgress = 0
        shareLinkID = nil
        let client = LinkServerClient(base: base, token: token)
        shareClient = client
        let metadata = AppMetadata(bundleID: bundleID, name: item.name, version: item.version ?? "1")
        shareTask = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await client.upload(
                    file: item.url, metadata: metadata,
                    linkID: { link in
                        Task { @MainActor in self.shareLinkID = link }
                    },
                    progress: { fraction in
                        Task { @MainActor in self.shareProgress = max(self.shareProgress, fraction) }
                    }
                )
                if let icon = item.icon {
                    try? await client.uploadIcon(id: url.lastPathComponent, data: icon)
                }
                guard !Task.isCancelled else { return }
                self.liveLink = LiveLink(itemURL: item.url, url: url)
                self.sharing = nil
                self.shareTask = nil
            } catch is CancellationError {
                // cancelShare() already reset the state.
            } catch {
                guard !Task.isCancelled else { return }
                self.showToast((error as? LinkServerError)?.message ?? error.localizedDescription, error: true)
                if let id = self.shareLinkID {
                    Task.detached { try? await client.delete(id: id) }
                }
                self.sharing = nil
                self.shareTask = nil
                self.shareLinkID = nil
                self.shareClient = nil
            }
        }
    }

    func cancelShare() {
        shareTask?.cancel()
        shareTask = nil
        if let id = shareLinkID, let base = LinkServerSettings.serverURL,
           let token = LinkServerSettings.uploadToken {
            let client = LinkServerClient(base: base, token: token)
            Task.detached { try? await client.delete(id: id) }
        }
        shareLinkID = nil
        shareClient = nil
        sharing = nil
        shareProgress = 0
    }

    /// Stops the live install link: removes it from the link server so the
    /// URL stops working immediately instead of expiring after 24 hours.
    func stopShareLink() {
        retireLiveLink(notify: true)
    }

    private func retireLiveLink(notify: Bool) {
        guard let liveLink else { return }
        self.liveLink = nil
        let id = shareLinkID ?? liveLink.url.lastPathComponent
        if let shareClient {
            Task.detached { try? await shareClient.delete(id: id) }
        } else if let base = LinkServerSettings.serverURL,
                  let token = LinkServerSettings.uploadToken {
            let client = LinkServerClient(base: base, token: token)
            Task.detached { try? await client.delete(id: id) }
        }
        shareLinkID = nil
        shareClient = nil
        if notify { showToast("Install link stopped.") }
    }
}
