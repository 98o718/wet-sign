import AppKit
import SwiftUI
import UniformTypeIdentifiers

private let settingsWindowID = "settings"

@main
struct WetSignApp: App {
    @Environment(\.openWindow) private var openWindow
    private let settingsPlacement = SettingsWindowPlacement()

    var body: some Scene {
        Window("Wet Sign", id: "signer") {
            SignerView(openSettings: openSettings)
                .preferredColorScheme(.light)
                .background(WindowAttachment { settingsPlacement.signer = $0 })
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…", action: openSettings)
                    .keyboardShortcut(",")
            }
        }

        Window("Settings", id: settingsWindowID) {
            SigningSettings()
                .preferredColorScheme(.light)
                .background(WindowAttachment { settingsPlacement.attachSettings($0) })
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }

    private func openSettings() {
        settingsPlacement.positionBeforeReopening()
        openWindow(id: settingsWindowID)
    }
}

@MainActor
private final class SettingsWindowPlacement {
    weak var signer: NSWindow?
    private weak var settings: NSWindow?

    func attachSettings(_ window: NSWindow) {
        settings = window
        center(window)
    }

    func positionBeforeReopening() {
        guard let settings, !settings.isVisible else { return }
        center(settings)
    }

    private func center(_ window: NSWindow) {
        guard let signer, signer.isVisible, let screen = signer.screen else {
            window.center()
            return
        }
        let bounds = screen.visibleFrame
        let size = window.frame.size
        let x = max(bounds.minX, min(signer.frame.midX - size.width / 2, bounds.maxX - size.width))
        let y = max(bounds.minY, min(signer.frame.midY - size.height / 2, bounds.maxY - size.height))
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct WindowAttachment: NSViewRepresentable {
    let attach: (NSWindow) -> Void

    func makeNSView(context: Context) -> AttachmentView { AttachmentView(attach: attach) }

    func updateNSView(_ view: AttachmentView, context: Context) {}

    final class AttachmentView: NSView {
        private let attach: (NSWindow) -> Void

        init(attach: @escaping (NSWindow) -> Void) {
            self.attach = attach
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Window attachment is created in code only") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.attach(window)
            }
        }
    }
}

private struct SigningSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @State private var draft = ""
    @FocusState private var editingPrefix: Bool

    private var validPrefix: Bool { BundleID.normalizedPrefix(draft) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Settings")
                .font(.system(size: 27, design: .serif))
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 8) {
                Text("Bundle ID Prefix").font(.system(size: 13, weight: .semibold))
                    .accessibilityHidden(true)
                TextField("Bundle ID Prefix", text: $draft, prompt: Text("com."))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(.white.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(editingPrefix ? Palette.ink.opacity(0.68) : Palette.rule)
                            .allowsHitTesting(false)
                    }
                    .focused($editingPrefix)
                Text(validPrefix ? "Added before signing when missing. Leave blank to disable."
                                 : "Use a prefix such as com. or com.example.")
                    .font(.system(size: 12))
                    .foregroundStyle(validPrefix ? Palette.muted : Palette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                Rectangle().fill(Palette.rule).frame(height: 1)
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(InkButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Button("Save", action: save)
                        .buttonStyle(InkButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!validPrefix)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 33)
        .padding(.bottom, 20)
        .frame(width: 420)
        .background(Palette.paper.ignoresSafeArea())
        .foregroundStyle(Palette.text)
        .tint(Palette.ink)
        .defaultFocus($editingPrefix, true)
        .onAppear { draft = prefix }
    }

    private func save() {
        guard validPrefix else { return }
        prefix = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
    }
}

private enum FileKind {
    case ipa, certificate, profile

    var extensions: [String] {
        switch self {
        case .ipa: ["ipa"]
        case .certificate: ["p12", "pfx"]
        case .profile: ["mobileprovision"]
        }
    }

    var title: String {
        switch self {
        case .ipa: "IPA file"
        case .certificate: "Certificate"
        case .profile: "Provisioning profile"
        }
    }

    var formats: String { extensions.map { ".\($0)" }.joined(separator: " or ") }
    var contentTypes: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }
}

private enum Palette {
    static let paper = Color(red: 246.0 / 255, green: 235.0 / 255, blue: 216.0 / 255)
    static let text = Color(red: 0.127, green: 0.128, blue: 0.113)
    static let muted = Color(red: 0.337, green: 0.325, blue: 0.287)
    static let ink = Color(red: 0.122, green: 0.251, blue: 0.561)
    static let rule = Color(red: 0.450, green: 0.439, blue: 0.390).opacity(0.38)
    static let error = Color(red: 0.526, green: 0.191, blue: 0.149)
}

private struct InkButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let filled = prominent && isEnabled
        let foreground = filled ? Color.white : (isEnabled ? Palette.ink : Palette.muted)
        let background = filled ? Palette.ink.opacity(configuration.isPressed ? 0.79 : 1)
            : Palette.ink.opacity(configuration.isPressed ? 0.10 : (prominent ? 0.06 : 0))
        let shape = RoundedRectangle(cornerRadius: 4)

        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, prominent ? 16 : 8)
            .frame(minHeight: prominent ? 39 : 30)
            .foregroundStyle(foreground)
            .background(background, in: shape)
            .contentShape(shape)
    }
}

private struct IPABrowseControl: NSViewRepresentable {
    let label: String
    let enabled: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> BrowseButton {
        let button = BrowseButton()
        button.isBordered = false
        button.focusRingType = .none
        button.target = button
        button.action = #selector(BrowseButton.chooseFile)
        return button
    }

    func updateNSView(_ button: BrowseButton, context: Context) {
        button.isEnabled = enabled
        button.setAccessibilityLabel(label)
        button.choose = action
    }

    final class BrowseButton: NSButton {
        private static let tabKeyCode: UInt16 = 48
        private var showsTabFocus = false
        var choose: () -> Void = {}

        @objc func chooseFile() { choose() }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            let event = NSApp.currentEvent
            showsTabFocus = event?.type == .keyDown && event?.keyCode == Self.tabKeyCode
            needsDisplay = true
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            showsTabFocus = false
            needsDisplay = true
            return true
        }

        override func mouseDown(with event: NSEvent) {
            showsTabFocus = false
            needsDisplay = true
            super.mouseDown(with: event)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard showsTabFocus else { return }
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            NSColor.keyboardFocusIndicatorColor.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
    }
}

private struct SignerView: View {
    let openSettings: () -> Void

    private struct IPASelection: Sendable {
        let url: URL
        let id = UUID()
    }

    private let engine = SigningRunner.bundledEngine()
    private let stamp = Bundle.main.url(forResource: "WetSignStamp", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @State private var selection: IPASelection?
    @State private var originalBundleID: String?
    @State private var bundleIDText = ""
    @State private var readingBundleID = false
    @State private var credentials = SigningCredentials()
    @State private var savedCredentials: SigningCredentials?
    @State private var keychainBusy = true
    @State private var keychainFailure: String?
    @State private var confirmingForget = false
    @State private var signing = false
    @State private var dropTarget = false
    @State private var signedFile: URL?
    @State private var shareFailure: String?
    @State private var failure: String?

    private var ipa: URL? { selection?.url }

    private var canSign: Bool {
        engine != nil && ipa != nil && credentials.isComplete && !signing && !keychainBusy && !readingBundleID
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 24) {
                masthead.frame(width: 150, alignment: .leading)
                form
                    .padding(.leading, 24)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Palette.rule).frame(width: 1)
                    }
            }
            .frame(maxWidth: 800)
            .padding(.horizontal, 34)
            .padding(.top, 27)
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            footer
        }
        .frame(width: 722, height: 512)
        .background(Palette.paper.ignoresSafeArea())
        .foregroundStyle(Palette.text)
        .tint(Palette.ink)
        .task { await restoreCredentials() }
        .task(id: selection?.id) { await loadBundleID() }
        .alert("Remove saved signing credentials?", isPresented: $confirmingForget) {
            Button("Remove", role: .destructive, action: forgetCredentials)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Wet Sign will remove the certificate, provisioning profile, and password from Keychain.")
        }
        .alert("AirDrop", isPresented: Binding(get: { shareFailure != nil }, set: { if !$0 { shareFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareFailure ?? "")
        }
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let stamp {
                Image(nsImage: stamp)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 111)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("Sign an IPA")
                    .font(.system(size: 29, weight: .regular, design: .serif))
                    .tracking(-0.65)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text("Signing is local.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: openSettings) {
                Label("Settings", systemImage: "gearshape")
            }
            .buttonStyle(InkButtonStyle())
            .padding(.leading, -8)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 21) {
            VStack(alignment: .leading, spacing: 9) {
                sectionTitle("IPA file")
                ipaPicker
                bundleIDField
            }
            VStack(alignment: .leading, spacing: 9) {
                sectionTitle("Signing credentials")
                credentialFields
                keychainActions
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 19, weight: .semibold, design: .serif))
            .accessibilityAddTraits(.isHeader)
    }

    private var ipaPicker: some View {
        HStack(spacing: 11) {
            Image(systemName: ipa == nil ? "arrow.down.to.line" : "doc.zipper")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Palette.ink)
                .frame(width: 17)
            Text(ipa?.lastPathComponent ?? "Drop an IPA here")
                .font(.system(size: 13, weight: ipa == nil ? .regular : .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(ipa == nil ? "Browse…" : "Replace…")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 51)
        .background(dropTarget ? Palette.ink.opacity(0.10) : .white.opacity(0.23), in: RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4).strokeBorder(
                Palette.ink.opacity(dropTarget ? 0.90 : 0.48),
                style: StrokeStyle(lineWidth: 1, dash: ipa == nil ? [3, 3] : [])
            )
        }
        .accessibilityHidden(true)
        .overlay {
            IPABrowseControl(label: ipa.map { "Replace IPA, currently \($0.lastPathComponent)" } ?? "Choose an IPA file",
                             enabled: !signing) {
                chooseFile(.ipa)
            }
        }
        .help(ipa?.path ?? "Choose an IPA file")
        .onDrop(of: [.fileURL], isTargeted: $dropTarget, perform: acceptDrop)
        .animation(.easeOut(duration: 0.15), value: dropTarget)
    }

    private var credentialFields: some View {
        VStack(spacing: 0) {
            rule
            fileRow(.certificate, file: credentials.certificate)
            rule
            fileRow(.profile, file: credentials.profile)
            rule
            HStack(spacing: 10) {
                fieldLabel("Password")
                SecureField("If required by the certificate", text: $credentials.password)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .frame(height: 29)
                    .background(.white.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.rule).allowsHitTesting(false)
                    }
                    .accessibilityLabel("Certificate password")
            }
            .frame(minHeight: 46)
            rule
        }
        .disabled(signing || keychainBusy)
    }

    private var bundleIDField: some View {
        let resolution = try? BundleID.signingResolution(entered: bundleIDText, original: originalBundleID, prefix: prefix)
        let addedPrefix = resolution?.addedPrefix
        let placeholder = readingBundleID ? "Reading Bundle ID…" : (originalBundleID ?? "Keep original")

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("Bundle ID").font(.system(size: 13, weight: .medium))
                if addedPrefix != nil {
                    Text("Prefix added").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                }
            }
            .frame(width: 137, alignment: .leading)
            HStack(spacing: 0) {
                if let addedPrefix {
                    Text(addedPrefix).fontWeight(.semibold)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityHidden(true)
                }
                TextField(placeholder, text: $bundleIDText)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Bundle ID override")
                    .accessibilityHint(addedPrefix.map { "Automatically starts with \($0)" } ?? "")
            }
            .font(.system(size: 13, design: .monospaced))
            .padding(.horizontal, 8)
            .frame(height: 29)
            .background(.white.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.rule).allowsHitTesting(false)
            }
            .help(resolution?.override?.value ?? "Enter a Bundle ID covered by your provisioning profile.")
        }
        .disabled(ipa == nil || signing || readingBundleID)
    }

    private var keychainActions: some View {
        HStack(spacing: 5) {
            if keychainBusy {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Accessing Keychain")
            } else if let savedCredentials, savedCredentials == credentials {
                Label("Saved in Keychain", systemImage: "lock")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
            if savedCredentials != nil || keychainFailure != nil {
                Button("Forget…") { confirmingForget = true }
                    .buttonStyle(InkButtonStyle())
                    .help("Remove Wet Sign’s saved credentials from Keychain")
            }
            if savedCredentials != credentials {
                Button("Save to Keychain", action: saveCredentials)
                    .buttonStyle(InkButtonStyle())
                    .disabled(!credentials.isComplete)
            }
        }
        .disabled(keychainBusy || signing)
    }

    private var rule: some View {
        Rectangle().fill(Palette.rule).frame(height: 1)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 137, alignment: .leading)
    }

    private func fileRow(_ kind: FileKind, file: CredentialFile?) -> some View {
        HStack(spacing: 10) {
            fieldLabel(kind.title)
            Text(file?.name ?? kind.formats)
                .font(.system(size: 12))
                .foregroundStyle(file == nil ? Palette.muted : Palette.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(file == nil ? "Browse…" : "Replace…") { chooseFile(kind) }
                .buttonStyle(InkButtonStyle())
                .accessibilityLabel("\(file == nil ? "Choose" : "Replace") \(kind.title.lowercased())")
        }
        .frame(minHeight: 46)
        .help(file?.name ?? kind.formats)
    }

    @ViewBuilder private var feedback: some View {
        let signingIssue = failure ?? (engine == nil ? "Signing tool unavailable. Open the assembled Wet Sign.app bundle." : nil)
        let issues = [signingIssue, keychainFailure].compactMap { $0 }
        if !issues.isEmpty {
            notice(issues.joined(separator: "\n"))
        } else {
            Spacer(minLength: 0)
        }
    }

    private func notice(_ detail: String) -> some View {
        Text(detail)
            .font(.system(size: 12))
            .foregroundStyle(Palette.error)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(Palette.error.opacity(0.05))
            .overlay(alignment: .leading) { Rectangle().fill(Palette.error).frame(width: 2) }
            .help(detail)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            rule
            if let signedFile {
                resultRow(signedFile)
                rule
            }
            HStack(spacing: 10) {
                feedback
                if canSign {
                    Text("⌘↩")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .accessibilityHidden(true)
                }
                Button(action: sign) {
                    HStack(spacing: 8) {
                        if signing { ProgressView().controlSize(.small) }
                        Text(signing ? "Signing…" : "Sign & Save…")
                    }
                }
                .buttonStyle(InkButtonStyle(prominent: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSign)
            }
            .padding(.vertical, 13)
        }
        .frame(maxWidth: 800)
        .padding(.horizontal, 34)
        .frame(maxWidth: .infinity)
    }

    private func resultRow(_ file: URL) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 21))
                    .foregroundStyle(Palette.ink)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Signed IPA")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .help("Drag the signed IPA to another app or folder.")
            .onDrag { NSItemProvider(object: file as NSURL) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                .buttonStyle(InkButtonStyle())
            Button { shareViaAirDrop(file) } label: {
                Label("AirDrop…", systemImage: "airdrop")
            }
            .buttonStyle(InkButtonStyle())
        }
        .padding(.vertical, 8)
    }

    private func shareViaAirDrop(_ file: URL) {
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            shareFailure = "The signed IPA was moved or is no longer accessible."
            return
        }
        let items = [file as NSURL]
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: items) else {
            shareFailure = "AirDrop is currently unavailable. You can still find the signed IPA in Finder."
            return
        }
        service.perform(withItems: items)
    }

    private func restoreCredentials() async {
        defer { keychainBusy = false }
        do {
            let stored = try await Task.detached { try CredentialKeychain.load() }.value
            savedCredentials = stored
            if let stored { credentials = stored }
        } catch {
            keychainFailure = error.localizedDescription
        }
    }

    private func saveCredentials() {
        guard !keychainBusy, !signing, credentials.isComplete else { return }
        let snapshot = credentials
        keychainBusy = true
        Task {
            defer { keychainBusy = false }
            await persistCredentials(snapshot)
        }
    }

    private func persistCredentials(_ snapshot: SigningCredentials) async {
        do {
            try await Task.detached { try CredentialKeychain.save(snapshot) }.value
            savedCredentials = snapshot
            keychainFailure = nil
        } catch {
            keychainFailure = "Could not save credentials. \(error.localizedDescription)"
        }
    }

    private func forgetCredentials() {
        guard !keychainBusy, !signing else { return }
        keychainBusy = true
        Task {
            defer { keychainBusy = false }
            do {
                try await Task.detached { try CredentialKeychain.remove() }.value
                credentials = SigningCredentials()
                savedCredentials = nil
                keychainFailure = nil
            } catch {
                keychainFailure = "Could not remove credentials. \(error.localizedDescription)"
            }
        }
    }

    private func chooseFile(_ kind: FileKind) {
        let panel = NSOpenPanel()
        panel.title = "Choose \(kind.title)"
        panel.prompt = "Choose"
        panel.allowedContentTypes = kind.contentTypes
        if panel.runModal() == .OK, let url = panel.url { select(url, as: kind) }
    }

    private func select(_ url: URL, as kind: FileKind) {
        guard !signing else { return }
        failure = nil
        guard url.isFileURL, kind.extensions.contains(url.pathExtension.lowercased()),
              (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            failure = "Choose a \(kind.formats) file."
            return
        }
        switch kind {
        case .ipa:
            selection = IPASelection(url: url)
            originalBundleID = nil
            bundleIDText = ""
            readingBundleID = true
        case .certificate, .profile:
            guard let contents = try? Data(contentsOf: url), !contents.isEmpty else {
                failure = "Could not read \(url.lastPathComponent)."
                return
            }
            let file = CredentialFile(name: url.lastPathComponent, contents: contents)
            if kind == .certificate {
                if credentials.certificate?.contents != contents { credentials.password = "" }
                credentials.certificate = file
            } else {
                credentials.profile = file
            }
        }
    }

    private func loadBundleID() async {
        guard readingBundleID, let selection else { return }
        let bundleID = await Task.detached(priority: .userInitiated) { IPAInfo.bundleID(at: selection.url) }.value
        guard !Task.isCancelled, self.selection?.id == selection.id else { return }
        originalBundleID = bundleID
        bundleIDText = bundleID ?? ""
        readingBundleID = false
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !signing, let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            DispatchQueue.main.async {
                guard let url else { return }
                select(url, as: .ipa)
            }
        }
        return true
    }

    private func sign() {
        guard canSign, let engine, let ipa else { return }
        let bundleID: BundleID?
        do {
            bundleID = try BundleID.signingOverride(entered: bundleIDText, original: originalBundleID, prefix: prefix)
        } catch {
            failure = error.localizedDescription
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save Signed IPA"
        panel.prompt = "Sign & Save"
        panel.allowedContentTypes = FileKind.ipa.contentTypes
        panel.directoryURL = ipa.deletingLastPathComponent()
        panel.nameFieldStringValue = ipa.deletingPathExtension().lastPathComponent + "-signed.ipa"
        guard panel.runModal() == .OK, let output = panel.url else { return }

        let request = SigningRequest(engine: engine, ipa: ipa, credentials: credentials, bundleID: bundleID, output: output)
        failure = nil
        signedFile = nil
        signing = true
        Task {
            defer { signing = false }
            do {
                try await Task.detached(priority: .userInitiated) { try SigningRunner.sign(request) }.value
                signedFile = output
                if savedCredentials != request.credentials { await persistCredentials(request.credentials) }
            } catch let error as SigningFailure {
                failure = error.message
            } catch {
                let cause = error as NSError
                failure = "Could not access a required file. Check the inputs and destination. (\(cause.domain) \(cause.code))"
            }
        }
    }
}
