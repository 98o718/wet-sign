import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct WetSignApp: App {
    private let auxiliaryWindows = AuxiliaryWindows()

    var body: some Scene {
        Window("Wet Sign", id: "signer") {
            SignerView(openSettings: openSettings)
                .keyboardFocusFeedback()
                .background(WindowAttachment { auxiliaryWindows.signer = $0 })
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Wet Sign") {
                    auxiliaryWindows.show("About Wet Sign") { AboutWetSign(close: $0) }
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…", action: openSettings)
                    .keyboardShortcut(",")
            }
        }
    }

    private func openSettings() {
        auxiliaryWindows.show("Settings") { SigningSettings(close: $0) }
    }
}

@MainActor
private final class AuxiliaryWindows {
    weak var signer: NSWindow?
    private var windows: [String: AuxiliaryWindow] = [:]

    func show<Content: View>(_ title: String, content: (@escaping () -> Void) -> Content) {
        let window = windows[title] ?? makeWindow(title)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        } else if !window.isVisible {
            let titlebarHeight = max(0, window.frame.height - window.contentLayoutRect.maxY)
            let host = NSHostingView(rootView: content { [weak window] in window?.close() }
                .padding(.top, titlebarHeight)
                .background(MacWorkspaceBackground())
                .ignoresSafeArea()
                .keyboardFocusFeedback())
            if #available(macOS 13.3, *) {
                host.safeAreaRegions = []
            }
            window.contentView = host
            window.setFrame(NSRect(origin: window.frame.origin, size: host.fittingSize), display: false)
            center(window)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(_ title: String) -> AuxiliaryWindow {
        let window = AuxiliaryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 200),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.animationBehavior = .utilityWindow
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        windows[title] = window
        return window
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

private final class AuxiliaryWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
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

@MainActor
private final class AirDropPresentation: NSObject, NSSharingServiceDelegate {
    weak var anchor: NSView?
    private let service = NSSharingService(named: .sendViaAirDrop)

    func share(_ file: URL) -> Bool {
        let items = [file as NSURL]
        guard let service, service.canPerform(withItems: items) else { return false }
        service.delegate = self
        service.perform(withItems: items)
        return true
    }

    func anchoringView(for sharingService: NSSharingService, showRelativeTo rect: UnsafeMutablePointer<NSRect>,
                       preferredEdge: UnsafeMutablePointer<NSRectEdge>) -> NSView? {
        guard let anchor, anchor.window != nil else { return nil }
        rect.pointee = anchor.bounds
        preferredEdge.pointee = anchor.isFlipped ? .minY : .maxY
        return anchor
    }

    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        anchor?.window
    }

    func sharingService(_ sharingService: NSSharingService, transitionImageForShareItem item: Any,
                        contentRect: UnsafeMutablePointer<NSRect>) -> NSImage? {
        nil
    }
}

private struct AirDropAnchor: NSViewRepresentable {
    let presentation: AirDropPresentation

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) { presentation.anchor = view }
}

/// Monochrome AirDrop radar glyph, transcribed 1:1 from Resources/AirDropGlyph.svg
/// (bold: 64×64 viewBox, arcs r24/r12, stroke 5.5, dot r3.4 at (32,31)).
private struct AirDropGlyph: View {
    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let unit = side / 64
            ZStack {
                AirDropRings()
                    .stroke(style: StrokeStyle(lineWidth: 5.5 * unit, lineCap: .round))
                Circle()
                    .frame(width: 6.8 * unit, height: 6.8 * unit)
                    .offset(y: -unit)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

private struct AirDropRings: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let unit = min(rect.width, rect.height) / 64
        // (radius, endpoint y, half chord) per arc, from the SVG path data.
        let arcs: [(r: Double, y: Double, half: Double)] = [(24, 50.5, 14), (12, 40.5, 8)]
        for arc in arcs {
            let radius = arc.r * unit
            let half = arc.half * unit
            let endpointY = arc.y * unit
            let center = CGPoint(x: rect.midX, y: endpointY - sqrt(radius * radius - half * half))
            let start = atan2(endpointY - center.y, -half)
            let end = atan2(endpointY - center.y, half)
            // Each arc is its own subpath (SVG "M … A …"); without the move, addArc
            // would connect consecutive arcs with a straight chord across the notch.
            path.move(to: CGPoint(x: center.x - half, y: endpointY))
            path.addArc(center: center, radius: radius,
                        startAngle: .radians(start), endAngle: .radians(end + 2 * .pi),
                        clockwise: false)
        }
        return path
    }
}

private struct SigningSettings: View {
    let close: () -> Void
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @AppStorage(SigningPreferences.removeUnsupportedAppGroups) private var removeUnsupportedAppGroups = false
    @State private var removeGroupsDraft = false
    @State private var draft = ""
    @State private var serverDraft = ""
    @State private var tokenDraft = ""
    @State private var readDraft = ""
    @State private var profileDraft = ""
    @State private var profileStatus: String?
    @State private var profileFailed = false
    @State private var defaultHandlerName: String?
    @State private var isDefaultApp = false
    @State private var settingDefault = false
    @State private var defaultFailed = false
    @FocusState private var prefixFocused: Bool

    private var validPrefix: Bool { BundleID.normalizedPrefix(draft) != nil }
    private var validServer: Bool {
        serverDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || LinkServerSettings.normalized(serverDraft) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Settings")
                .font(.system(size: 25, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            prefixField
            Toggle("Remove unsupported App Groups", isOn: $removeGroupsDraft)
                .help("Only groups allowed by each profile are kept. Extensions may lose access to shared data.")
            defaultAppField
            linkServerField
            profileField

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: close)
                    .macSigningButton()
                    .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    Text("Save")
                        .padding(.horizontal, 14)
                        .frame(minHeight: 32)
                }
                .buttonStyle(MacGlassButtonStyle(tint: SigningTheme.ink.opacity(0.26), foreground: SigningTheme.ink))
                .keyboardFocusRing(in: Capsule())
                .keyboardShortcut(.defaultAction)
                .disabled(!validPrefix || !validServer)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 19)
        .frame(width: 444)
        .foregroundStyle(SigningTheme.text)
        .tint(SigningTheme.ink)
        .onAppear {
            draft = prefix
            removeGroupsDraft = removeUnsupportedAppGroups
            serverDraft = LinkServerSettings.serverURL?.absoluteString ?? ""
            tokenDraft = LinkServerSettings.uploadToken ?? ""
            readDraft = LinkServerSettings.readToken ?? ""
            refreshDefaultHandler()
        }
    }

    private var prefixField: some View {
        let outline = RoundedRectangle(cornerRadius: SigningTheme.controlRadius)

        return VStack(alignment: .leading, spacing: 8) {
            Text("Bundle ID prefix")
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            TextField("Bundle ID prefix", text: $draft,
                      prompt: Text("com.example.").signingPlaceholder())
                .textFieldStyle(.plain)
                .font(.system(.body))
                .padding(.horizontal, 10)
                .frame(height: 34)
                .signingSurface(radius: SigningTheme.controlRadius, fill: SigningTheme.input)
                .macPointerFeedback(in: outline)
                .focused($prefixFocused)
                .overlay {
                    if prefixFocused {
                        outline.strokeBorder(SigningTheme.ink).allowsHitTesting(false)
                    }
                }
                .onSubmit(save)
            Text(validPrefix
                 ? "Applied before signing when the Bundle ID is missing this prefix. Leave blank to turn it off."
                 : "Use a prefix such as com. or com.example.")
                .font(.footnote)
                .foregroundStyle(validPrefix ? SigningTheme.muted : SigningTheme.error)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(16)
        .signingSurface()
    }

    private var defaultAppField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("IPA files")
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            HStack(spacing: 7) {
                Button(action: setDefaultApp) {
                    Label(settingDefault ? "Setting…" : "Make Default for IPA", systemImage: "app.badge")
                }
                .macSigningButton(appearance: .quiet)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(isDefaultApp || settingDefault)
                .help("Open IPA files in Wet Sign by default")
                Spacer(minLength: 0)
                if isDefaultApp {
                    Label("Default", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(SigningTheme.success)
                }
            }
            Text(defaultHandlerText)
                .font(.footnote)
                .foregroundStyle(defaultFailed ? SigningTheme.error : SigningTheme.muted)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(16)
        .signingSurface()
    }

    private var defaultHandlerText: String {
        if defaultFailed {
            return "Could not change the default app. In Finder, use Get Info > Change All… on an IPA file instead."
        }
        if isDefaultApp {
            return "Double-clicking an IPA file opens it in Wet Sign."
        }
        if let defaultHandlerName {
            return "\(defaultHandlerName) currently opens IPA files."
        }
        return "No app currently opens IPA files by default."
    }

    private func refreshDefaultHandler() {
        guard let type = FileKind.ipa.contentTypes.first,
              let handler = NSWorkspace.shared.urlForApplication(toOpen: type),
              let handlerID = Bundle(url: handler)?.bundleIdentifier else {
            defaultHandlerName = nil
            isDefaultApp = false
            return
        }
        isDefaultApp = handlerID == Bundle.main.bundleIdentifier
        defaultHandlerName = handler.deletingPathExtension().lastPathComponent
    }

    private func setDefaultApp() {
        guard !settingDefault, !isDefaultApp,
              let type = FileKind.ipa.contentTypes.first else { return }
        settingDefault = true
        defaultFailed = false
        Task {
            defer { settingDefault = false }
            do {
                try await NSWorkspace.shared.setDefaultApplication(
                    at: Bundle.main.bundleURL, toOpen: type)
                refreshDefaultHandler()
                if !isDefaultApp { defaultFailed = true }
            } catch {
                defaultFailed = true
            }
        }
    }

    private var linkServerField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Install link server")
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            TextField("Install link server", text: $serverDraft,
                      prompt: Text("https://share.example.com").signingPlaceholder())
                .textFieldStyle(.plain)
                .font(.system(.body))
                .padding(.horizontal, 10)
                .frame(height: 34)
                .signingSurface(radius: SigningTheme.controlRadius, fill: SigningTheme.input)
                .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
            SecureField("Upload token", text: $tokenDraft,
                        prompt: Text("Upload token").signingPlaceholder())
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .signingSurface(radius: SigningTheme.controlRadius, fill: SigningTheme.input)
                .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
            SecureField("Read token", text: $readDraft,
                        prompt: Text("Read token").signingPlaceholder())
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .signingSurface(radius: SigningTheme.controlRadius, fill: SigningTheme.input)
                .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
            Text(validServer
                 ? "Upload token publishes links; read token lets devices browse and install."
                 : "Enter a valid https:// address.")
                .font(.footnote)
                .foregroundStyle(validServer ? SigningTheme.muted : SigningTheme.error)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(16)
        .signingSurface()
    }

    private var profileField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Configuration profile")
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            HStack(spacing: 7) {
                Button { copyProfile(includeToken: true) } label: {
                    Label("Full Config", systemImage: "key")
                }
                .macSigningButton(appearance: .quiet)
                .fixedSize(horizontal: true, vertical: false)
                .help("Copy settings including the upload token — keep it private")
                Button { copyProfile(includeToken: false) } label: {
                    Label("Reader Config", systemImage: "person.2")
                }
                .macSigningButton(appearance: .quiet)
                .fixedSize(horizontal: true, vertical: false)
                .help("Copy settings without the upload token, for other users")
                Button { pasteProfile() } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .macSigningButton(appearance: .quiet)
                .fixedSize(horizontal: true, vertical: false)
                .help("Apply a configuration profile from the clipboard")
                Spacer(minLength: 0)
            }
            HStack(spacing: 7) {
                TextField("Paste config", text: $profileDraft,
                          prompt: Text("Base64 configuration").signingPlaceholder())
                    .textFieldStyle(.plain)
                    .font(.system(.footnote))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .signingSurface(radius: SigningTheme.controlRadius, fill: SigningTheme.input)
                    .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
                Button("Apply") { applyProfile() }
                    .macSigningButton()
                    .disabled(profileDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(profileStatus ?? "Full config includes the upload token. Reader config lets others browse and install apps without upload access. Applying replaces the current server settings.")
                .font(.footnote)
                .foregroundStyle(profileFailed ? SigningTheme.error : (profileStatus == nil ? SigningTheme.muted : SigningTheme.success))
                .lineLimit(3, reservesSpace: true)
        }
        .padding(16)
        .signingSurface()
    }

    private func copyProfile(includeToken: Bool) {
        guard let encoded = LinkConfigCodec.export(includeToken: includeToken) else {
            profileStatus = "Could not encode the settings."
            profileFailed = true
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(encoded, forType: .string)
        profileStatus = includeToken ? "Full config copied." : "Reader config copied."
        profileFailed = false
    }

    private func pasteProfile() {
        guard let raw = NSPasteboard.general.string(forType: .string),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            profileStatus = "Clipboard is empty."
            profileFailed = true
            return
        }
        profileDraft = raw
        applyProfile()
    }

    private func applyProfile() {
        if LinkConfigCodec.apply(profileDraft) {
            profileDraft = ""
            serverDraft = LinkServerSettings.serverURL?.absoluteString ?? ""
            tokenDraft = LinkServerSettings.uploadToken ?? ""
            readDraft = LinkServerSettings.readToken ?? ""
            profileStatus = "Configuration applied."
            profileFailed = false
        } else {
            profileStatus = "Invalid configuration string."
            profileFailed = true
        }
    }

    private func save() {
        guard validPrefix, validServer else { return }
        removeUnsupportedAppGroups = removeGroupsDraft
        prefix = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        LinkServerSettings.serverURL = LinkServerSettings.normalized(serverDraft)
        LinkServerSettings.setUploadToken(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        LinkServerSettings.setReadToken(readDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        close()
    }
}

private struct AboutWetSign: View {
    let close: () -> Void
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                SigningStamp(width: 76)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Wet Sign")
                        .font(.system(size: 25, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Sign IPA files on this Mac.")
                        .font(.subheadline)
                        .foregroundStyle(SigningTheme.muted)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                if let version { detail("Version", value: version) }
                if let build { detail("Build", value: build) }
                detail("Signing engine", value: "zsign")
            }
            .padding(16)
            .signingSurface()

            Button(action: close) {
                Text("Close")
                    .padding(.horizontal, 16)
                    .frame(minHeight: 32)
            }
            .buttonStyle(MacGlassButtonStyle())
            .keyboardFocusRing(in: Capsule())
            .keyboardShortcut(.cancelAction)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 19)
        .frame(width: 390)
        .foregroundStyle(SigningTheme.text)
    }

    private func detail(_ title: String, value: String) -> some View {
        HStack {
            Text(title).fontWeight(.medium)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(SigningTheme.muted)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

private struct MacWorkspaceBackground: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                SigningTheme.canvas
                RadialGradient(colors: [SigningTheme.ink.opacity(0.34), .clear],
                               center: .topTrailing, startRadius: 8, endRadius: geometry.size.width * 0.50)
                RadialGradient(colors: [SigningTheme.ink.opacity(0.21), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: geometry.size.width * 0.38)
            }
        }
        .ignoresSafeArea()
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

private struct IPAButtonStyle: ButtonStyle {
    let selected: Bool
    let dropTarget: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        return configuration.label
            .workspaceGlass(tint: SigningTheme.ink.opacity(enabled ? 0.14 : 0.07), in: shape)
            .overlay {
                shape.fill(SigningTheme.ink.opacity(dropTarget ? 0.08 : 0))
                    .overlay {
                        shape.strokeBorder(
                            SigningTheme.ink.opacity(dropTarget ? 0.8 : 0.30),
                            style: StrokeStyle(lineWidth: dropTarget ? 2 : 1, dash: selected || dropTarget ? [] : [5, 4])
                        )
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: dropTarget)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .macPointerFeedback(in: shape, isPressed: configuration.isPressed, scalesOnPress: false)
    }
}

private struct SignerView: View {
    let openSettings: () -> Void

    private struct IPASelection: Sendable {
        let url: URL
        let id = UUID()
    }

    private let engine = SigningRunner.bundledEngine()
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @State private var selection: IPASelection?
    @State private var originalBundleID: String?
    @State private var appIcon: Data?
    @State private var bundleIDText = ""
    @State private var readingBundleID = false
    @State private var credentials = SigningCredentials()
    @State private var savedCredentials: SigningCredentials?
    @State private var keychainBusy = true
    @State private var keychainFailure: String?
    @State private var confirmingForget = false
    @State private var managingProfiles = false
    @State private var profileFailure: String?
    @State private var signing = false
    @State private var choosingFile = false
    @State private var dropTarget = false
    @State private var signedFile: URL?
    @State private var airDrop = AirDropPresentation()
    @StateObject private var linkShare = InstallLinkShare()
    @StateObject private var appsPublish = AppsPublish()
    @State private var copiedLink = false
    @State private var shareFailure: String?
    @State private var failure: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: Field?

    private enum Field { case bundleID, password }

    private var ipa: URL? { selection?.url }

    private var canSign: Bool {
        engine != nil && ipa != nil && credentials.isComplete && !signing && !keychainBusy && !readingBundleID
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .foregroundStyle(SigningTheme.text)
            ViewThatFits(in: .vertical) {
                signingPanels.fixedSize(horizontal: false, vertical: true)
                ScrollView { signingPanels }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            footer
        }
        .frame(width: 816, height: 470)
        .background(MacWorkspaceBackground())
        .tint(SigningTheme.ink)
        .task { await restoreCredentials() }
        .task(id: selection?.id) { await loadAppInfo() }
        .onOpenURL { url in select(url, as: .ipa) }
        .onDisappear {
            linkShare.stop()
            appsPublish.cancel()
        }
        .sheet(isPresented: $managingProfiles) { profileManager }
        .alert("Remove saved signing credentials?", isPresented: $confirmingForget) {
            Button("Remove", role: .destructive, action: forgetCredentials)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Wet Sign will remove the certificate, provisioning profile, and password from Keychain.")
        }
    }

    private var signingPanels: some View {
        HStack(alignment: .top, spacing: 16) {
            packagePanel.frame(width: 328)
            credentialsPanel
        }
        .foregroundStyle(SigningTheme.text)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var header: some View {
        HStack(spacing: 14) {
            SigningStamp(width: 66)
            Text("Sign an IPA")
                .font(.system(size: 29, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: openSettings) {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.iconOnly)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(MacGlassButtonStyle())
            .keyboardFocusRing(in: Circle())
            .help("Bundle ID prefix settings")
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 7)
    }

    private var packagePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            panelTitle("App file")
            ipaPicker
            bundleIDField
        }
        .padding(18)
        .frame(minHeight: 300, alignment: .topLeading)
        .signingSurface()
    }

    private var credentialsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelTitle("Signing credentials")
            VStack(spacing: 0) {
                fileRow(.certificate, file: credentials.certificate, symbol: "key")
                rule.padding(.leading, 46)
                profilesRow
            }
            .disabled(signing || keychainBusy)
            passwordField
            keychainActions
            if !credentials.isComplete {
                Text("A certificate signs the app. The provisioning profile must cover its final Bundle ID.")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(minHeight: 300, alignment: .topLeading)
        .signingSurface()
    }

    private var selectedProfile: CredentialFile? {
        guard ipa != nil, !readingBundleID,
              let resolution = try? BundleID.signingResolution(entered: bundleIDText, original: originalBundleID, prefix: prefix),
              let identifier = resolution.override?.value ?? originalBundleID else { return nil }
        return try? credentials.profile(for: identifier)
    }

    private var profileSelectionText: String {
        if ipa == nil { return "Select an IPA to choose a profile" }
        if readingBundleID { return "Reading Bundle ID…" }
        if let profile = selectedProfile { return "Main app: \(profile.name)" }
        if credentials.profiles.isEmpty { return "Add a provisioning profile" }
        if (try? BundleID.signingResolution(entered: bundleIDText, original: originalBundleID, prefix: prefix)) == nil {
            return "Check the Bundle ID and prefix"
        }
        if originalBundleID == nil && bundleIDText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a Bundle ID to choose a profile"
        }
        return "No matching valid profile"
    }

    private var profilesRow: some View {
        HStack(spacing: 10) {
            SigningGlyph(symbol: "checkmark.shield", size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text("Provisioning profiles · \(credentials.profiles.count)")
                    .font(.subheadline.weight(.semibold))
                Text(profileSelectionText)
                    .font(.footnote)
                    .foregroundStyle(ipa != nil && !readingBundleID && selectedProfile == nil && !credentials.profiles.isEmpty
                                     ? SigningTheme.error : SigningTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Manage…") { profileFailure = nil; managingProfiles = true }
                .macSigningButton()
                .accessibilityLabel("Manage provisioning profiles")
        }
        .frame(minHeight: 51)
        .help(profileSelectionText)
    }

    private var profileManager: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Provisioning profiles")
                        .font(.system(.title3, design: .serif, weight: .semibold))
                    Text("Add profiles for the app and its extensions. Each is matched by Bundle ID.")
                        .font(.footnote)
                        .foregroundStyle(SigningTheme.muted)
                }
                Spacer()
                Button("Add…") { chooseFile(.profile) }
                    .macSigningButton()
            }
            if let profileFailure {
                SigningNotice(message: profileFailure, isError: true)
            }
            if credentials.profiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                        .font(.title2)
                        .foregroundStyle(SigningTheme.muted)
                    Text("No profiles added")
                        .font(.subheadline.weight(.semibold))
                    Text("Add a .mobileprovision file to get started.")
                        .font(.footnote)
                        .foregroundStyle(SigningTheme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(credentials.profiles, id: \.contents) { profile in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(profile.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if profile == selectedProfile {
                                        Text("Selected for main app")
                                            .font(.footnote)
                                            .foregroundStyle(SigningTheme.success)
                                    }
                                }
                                Spacer(minLength: 0)
                                Button("Remove") { credentials.profiles.removeAll { $0.contents == profile.contents } }
                                    .macSigningButton()
                                    .accessibilityLabel("Remove \(profile.name)")
                            }
                            .padding(.vertical, 9)
                            rule
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            HStack {
                Text("Changes are saved to Keychain when you save or sign.")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                Spacer()
                Button("Done") { managingProfiles = false }
                    .macSigningButton()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480, height: 340)
        .foregroundStyle(SigningTheme.text)
        .tint(SigningTheme.ink)
        .background(MacWorkspaceBackground())
    }

    private func panelTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(.title3, design: .serif, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var ipaPicker: some View {
        Button { chooseFile(.ipa) } label: {
            VStack(spacing: 7) {
                AppIcon(data: appIcon, size: 44, fallbackSymbol: ipa == nil ? "doc.badge.plus" : "doc.zipper")
                Text(ipa?.lastPathComponent ?? "Drop an IPA here")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                Label(ipa == nil ? "Browse files" : "Replace IPA", systemImage: "folder")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SigningTheme.ink)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 127)
        }
        .buttonStyle(IPAButtonStyle(selected: ipa != nil, dropTarget: dropTarget))
        .keyboardFocusRing(in: RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel(ipa.map { "Replace IPA, currently \($0.lastPathComponent)" } ?? "Choose an IPA file")
        .keyboardShortcut("o", modifiers: .command)
        .disabled(signing)
        .help(ipa?.path ?? "Choose an IPA file")
        .onDrop(of: [.fileURL], isTargeted: $dropTarget, perform: acceptDrop)
    }

    private var bundleIDField: some View {
        let resolution = try? BundleID.signingResolution(entered: bundleIDText, original: originalBundleID, prefix: prefix)
        let addedPrefix = resolution?.addedPrefix
        let placeholder = readingBundleID ? "Reading Bundle ID…" : (originalBundleID ?? "Keep original")

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Bundle ID")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(addedPrefix == nil ? "Optional" : "Prefix applied")
                    .font(.caption)
                    .foregroundStyle(addedPrefix == nil ? SigningTheme.muted : SigningTheme.ink)
            }
            .accessibilityHidden(true)
            HStack(spacing: 0) {
                if let addedPrefix {
                    Text(addedPrefix)
                        .fontWeight(.semibold)
                        .foregroundStyle(SigningTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityHidden(true)
                }
                TextField("Bundle ID override", text: $bundleIDText,
                          prompt: Text(placeholder).signingPlaceholder())
                    .textFieldStyle(.plain)
                    .focused($focusedField, equals: .bundleID)
                    .accessibilityLabel("Bundle ID override")
                    .accessibilityHint(addedPrefix.map { "Automatically starts with \($0)" } ?? "Optional")
            }
            .font(.system(.subheadline))
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(fieldBackground(.bundleID))
            .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
            .help(resolution?.override?.value ?? "Enter a Bundle ID covered by your provisioning profile.")
        }
        .disabled(ipa == nil || signing || readingBundleID)
    }

    private var passwordField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Certificate password")
                .font(.subheadline.weight(.semibold))
                .accessibilityHidden(true)
            SecureField("Certificate password", text: $credentials.password,
                        prompt: Text("If required by the certificate").signingPlaceholder())
                .textFieldStyle(.plain)
                .font(.subheadline)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(fieldBackground(.password))
                .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
                .focused($focusedField, equals: .password)
                .accessibilityLabel("Certificate password")
        }
        .disabled(signing || keychainBusy)
    }

    private func fieldBackground(_ field: Field) -> some View {
        let shape = RoundedRectangle(cornerRadius: SigningTheme.controlRadius)
        return shape.fill(SigningTheme.input)
            .overlay {
                shape.strokeBorder(
                    focusedField == field ? SigningTheme.ink : SigningTheme.line
                )
                    .allowsHitTesting(false)
            }
    }

    private var keychainActions: some View {
        HStack(spacing: 7) {
            if keychainBusy {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Accessing Keychain")
            } else if savedCredentials == credentials {
                Label("Saved in Keychain", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
            }
            Spacer(minLength: 0)
            if savedCredentials != nil || keychainFailure != nil {
                Button("Forget…") { confirmingForget = true }
                    .macSigningButton(appearance: .quiet, destructive: true)
                    .help("Remove Wet Sign’s saved credentials from Keychain")
            }
            if savedCredentials != credentials {
                Button("Save to Keychain", action: saveCredentials)
                    .macSigningButton(appearance: .quiet)
                    .disabled(!credentials.isComplete && savedCredentials == nil)
            }
        }
        .frame(minHeight: 32)
        .disabled(keychainBusy || signing)
    }

    private var rule: some View {
        Rectangle().fill(SigningTheme.line).frame(height: 1).accessibilityHidden(true)
    }

    private func fileRow(_ kind: FileKind, file: CredentialFile?, symbol: String) -> some View {
        HStack(spacing: 10) {
            SigningGlyph(symbol: symbol, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title).font(.subheadline.weight(.semibold))
                Text(file?.name ?? kind.formats)
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button(kind == .profile ? "Add…" : (file == nil ? "Browse…" : "Replace…")) { chooseFile(kind) }
                .macSigningButton()
                .accessibilityLabel("\(kind == .profile ? "Add" : (file == nil ? "Choose" : "Replace")) \(kind.title.lowercased())")
        }
        .frame(minHeight: 51)
        .help(file?.name ?? kind.formats)
    }

    private var footer: some View {
        let signingIssue = failure ?? (engine == nil ? "Signing tool unavailable. Open the assembled Wet Sign.app bundle." : nil)

        return VStack(spacing: 10) {
            if let signingIssue {
                SigningNotice(message: signingIssue, isError: true)
                    .lineLimit(3)
                    .help(signingIssue)
            }
            if let keychainFailure {
                SigningNotice(message: keychainFailure, isError: true)
                    .lineLimit(3)
                    .help(keychainFailure)
            }
            HStack(spacing: 12) {
                footerStatus
                signButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 13)
    }

    private var footerStatus: some View {
        let appearance: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .bottomLeading))
        let animation: Animation = signedFile == nil || reduceMotion
            ? .easeInOut(duration: 0.15)
            : .spring(response: 0.32, dampingFraction: 1)

        return Label(readiness, systemImage: canSign ? "checkmark.circle" : "info.circle")
            .font(.subheadline)
            .foregroundStyle(canSign ? SigningTheme.success : SigningTheme.muted)
            .padding(.horizontal, 13)
            .frame(minHeight: 38)
            .workspaceGlass()
            .opacity(signedFile == nil ? 1 : 0)
            .accessibilityHidden(signedFile != nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomLeading) {
                if let signedFile {
                    resultRow(signedFile)
                        .transition(.asymmetric(insertion: appearance, removal: .opacity))
                }
            }
            .animation(animation, value: signedFile)
    }

    private var signButton: some View {
        Button(action: sign) {
            HStack(spacing: 8) {
                if signing {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else {
                    Image(systemName: "signature").accessibilityHidden(true)
                }
                Text(signing ? "Signing…" : "Sign & Save…")
            }
            .padding(.horizontal, 15)
            .frame(minWidth: 174, minHeight: 38)
        }
        .buttonStyle(MacGlassButtonStyle(tint: SigningTheme.ink.opacity(0.26), foreground: SigningTheme.ink))
        .keyboardFocusRing(in: Capsule())
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSign)
    }

    private var readiness: String {
        if signing { return "Signing on this Mac" }
        if engine == nil { return "Signing unavailable" }
        if keychainBusy { return "Accessing Keychain…" }
        if ipa == nil { return "Choose an IPA to begin" }
        if readingBundleID { return "Reading app information…" }
        if !credentials.isComplete {
            return signedFile == nil ? "Add a certificate and provisioning profile" : "Add credentials to sign another IPA"
        }
        return "Ready to sign on this Mac"
    }

    private func resultRow(_ file: URL) -> some View {
        Group {
            if case .publishing(let fraction) = appsPublish.state {
                publishProgressRow(fraction)
            } else if case .done(let name) = appsPublish.state {
                publishDoneRow(name)
            } else {
                HStack(spacing: 8) {
                    resultIdentity(file)
                    resultActions(file)
                }
            }
        }
        .padding(8)
        .workspaceGlass(tint: SigningTheme.success.opacity(0.20), in: RoundedRectangle(cornerRadius: 14))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: linkShare.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: appsPublish.state)
        .onChange(of: linkShare.phase) { _ in copiedLink = false }
    }

    private func publishProgressRow(_ fraction: Double) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text("Adding to Apps…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SigningTheme.success)
                Text("\(Int(fraction * 100))%")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
            }
            Spacer(minLength: 0)
            Button("Cancel") { appsPublish.cancel() }
                .macSigningButton(appearance: .quiet, destructive: true)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func publishDoneRow(_ name: String) -> some View {
        HStack(spacing: 8) {
            SigningGlyph(symbol: "checkmark", size: 32, foreground: SigningTheme.success, fill: SigningTheme.surface)
            VStack(alignment: .leading, spacing: 3) {
                Text("Added to Apps")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SigningTheme.success)
                Text(name)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button { appsPublish.cancel() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 18)
            }
            .macSigningButton(appearance: .quiet)
            .accessibilityLabel("Dismiss")
        }
    }

    @ViewBuilder
    private func resultIdentity(_ file: URL) -> some View {
        switch linkShare.phase {
        case .starting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 32, height: 32)
                    .accessibilityLabel("Creating install link")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Creating install link…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SigningTheme.success)
                    Text(linkShare.detail ?? "Uploading to the link server…")
                        .font(.footnote)
                        .foregroundStyle(SigningTheme.muted)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .live(let url):
            HStack(spacing: 8) {
                SigningGlyph(symbol: "link", size: 32, foreground: SigningTheme.success, fill: SigningTheme.surface)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Install link")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SigningTheme.success)
                    Text(url.absoluteString)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("Anyone with this link can install the app. The link expires after 24 hours.\n"
                + "Only devices registered in your provisioning profile can complete the install.")
        default:
            HStack(spacing: 8) {
                SigningGlyph(symbol: "checkmark", size: 32, foreground: SigningTheme.success, fill: SigningTheme.surface)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Signed IPA")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SigningTheme.success)
                    Text(file.lastPathComponent)
                        .font(.footnote)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .macPointerFeedback(in: RoundedRectangle(cornerRadius: SigningTheme.controlRadius))
            .help("\(file.lastPathComponent)\nDrag the signed IPA to another app or folder.")
            .onDrag { NSItemProvider(object: file as NSURL) }
        }
    }

    @ViewBuilder
    private func resultActions(_ file: URL) -> some View {
        switch linkShare.phase {
        case .starting:
            Button("Stop") { linkShare.stop() }
                .macSigningButton(appearance: .quiet)
                .fixedSize(horizontal: true, vertical: false)
                .help("Stop creating the install link")
        case .live(let url):
            Button { copyLink(url) } label: {
                // Reserve the wider "Copied" layout so the button does not resize on feedback.
                Label("Copied", systemImage: "doc.on.doc")
                    .opacity(0)
                    .accessibilityHidden(true)
                    .overlay {
                        Label(copiedLink ? "Copied" : "Copy", systemImage: copiedLink ? "checkmark" : "doc.on.doc")
                            .fixedSize()
                            .accessibilityLabel(copiedLink ? "Copied" : "Copy")
                    }
            }
            .macSigningButton()
            .fixedSize(horizontal: true, vertical: false)
            .help("Copy the install link")
            Button { linkShare.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .macSigningButton(appearance: .quiet, destructive: true)
            .fixedSize(horizontal: true, vertical: false)
            .help("Retire this install link")
            dismissButton
        default:
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                .macSigningButton()
                .fixedSize(horizontal: true, vertical: false)
            Button { shareViaAirDrop(file) } label: {
                AirDropGlyph()
                    .frame(width: 15, height: 15)
            }
            .macSigningButton(appearance: .quiet)
            .fixedSize(horizontal: true, vertical: false)
            .help("Share via AirDrop")
            .accessibilityLabel("Share via AirDrop")
            .background { AirDropAnchor(presentation: airDrop).allowsHitTesting(false) }
            .popover(isPresented: Binding(get: { shareFailure != nil }, set: { if !$0 { shareFailure = nil } }),
                     arrowEdge: .bottom) {
                Text(shareFailure ?? "")
                    .padding(14)
                    .frame(maxWidth: 280, alignment: .leading)
            }
            Button { linkShare.start(ipa: file) } label: {
                Image(systemName: "link")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
            }
            .macSigningButton(appearance: .quiet)
            .fixedSize(horizontal: true, vertical: false)
            .help("Create a temporary install link for this IPA")
            .accessibilityLabel("Share Link")
            .popover(isPresented: linkFailurePresented, arrowEdge: .bottom) {
                if case .failed(let message) = linkShare.phase {
                    Text(message)
                        .padding(14)
                        .frame(maxWidth: 280, alignment: .leading)
                }
            }
            if appsPublish.available {
                Button { appsPublish.publish(ipa: file) } label: {
                    Image(systemName: "plus.app")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 16)
                }
                .macSigningButton(appearance: .quiet)
                .fixedSize(horizontal: true, vertical: false)
                .help("Add to Apps — upload to the permanent library")
                .accessibilityLabel("Add to Apps")
                .disabled(signing || keychainBusy)
                .popover(isPresented: appsPublishFailurePresented, arrowEdge: .bottom) {
                    if case .failed(let message) = appsPublish.state {
                        Text(message)
                            .padding(14)
                            .frame(maxWidth: 280, alignment: .leading)
                    }
                }
            }
            dismissButton
        }
    }

    private var dismissButton: some View {
        Button {
            linkShare.stop()
            appsPublish.cancel()
            shareFailure = nil
            signedFile = nil
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 18)
        }
        .macSigningButton(appearance: .quiet)
        .accessibilityLabel("Dismiss signed IPA notification")
        .help("Dismiss")
    }

    private var linkFailurePresented: Binding<Bool> {
        Binding(
            get: { if case .failed = linkShare.phase { return true } else { return false } },
            set: { if !$0 { linkShare.clearFailure() } }
        )
    }

    private var appsPublishFailurePresented: Binding<Bool> {
        Binding(
            get: { if case .failed = appsPublish.state { return true } else { return false } },
            set: { if !$0 { appsPublish.clearFailure() } }
        )
    }

    private func copyLink(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        copiedLink = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copiedLink = false
        }
    }

    private func shareViaAirDrop(_ file: URL) {
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            shareFailure = "The signed IPA was moved or is no longer accessible."
            return
        }
        if !airDrop.share(file) {
            shareFailure = "AirDrop is currently unavailable. You can still find the signed IPA in Finder."
        }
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
        guard !keychainBusy, !signing, credentials.isComplete || savedCredentials != nil else { return }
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
        guard !signing, !choosingFile else { return }
        choosingFile = true
        Task { @MainActor in
            defer { choosingFile = false }
            let panel = NSOpenPanel()
            panel.title = "Choose \(kind.title)"
            panel.prompt = "Choose"
            panel.allowedContentTypes = kind.contentTypes
            if panel.runModal() == .OK, let url = panel.url { select(url, as: kind) }
        }
    }

    private func select(_ url: URL, as kind: FileKind) {
        guard !signing else { return }
        failure = nil
        if kind == .profile { profileFailure = nil }
        guard url.isFileURL, kind.extensions.contains(url.pathExtension.lowercased()),
              (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            let message = "Choose a \(kind.formats) file."
            if kind == .profile && managingProfiles { profileFailure = message } else { failure = message }
            return
        }
        switch kind {
        case .ipa:
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selection = IPASelection(url: url)
                originalBundleID = nil
                appIcon = nil
                bundleIDText = ""
                readingBundleID = true
            }
        case .certificate, .profile:
            guard let contents = try? Data(contentsOf: url), !contents.isEmpty else {
                let message = "Could not read \(url.lastPathComponent)."
                if kind == .profile && managingProfiles { profileFailure = message } else { failure = message }
                return
            }
            let file = CredentialFile(name: url.lastPathComponent, contents: contents)
            if kind == .certificate {
                if credentials.certificate?.contents != contents { credentials.password = "" }
                credentials.certificate = file
            } else {
                do { try credentials.addProfile(file) } catch {
                    if managingProfiles { profileFailure = error.localizedDescription } else { failure = error.localizedDescription }
                }
            }
        }
    }

    private func loadAppInfo() async {
        guard readingBundleID, let selection else { return }
        let info = await Task.detached(priority: .userInitiated) { IPAInfo.read(at: selection.url) }.value
        guard !Task.isCancelled, self.selection?.id == selection.id else { return }
        originalBundleID = info.bundleID
        bundleIDText = info.bundleID ?? ""
        appIcon = info.icon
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
        guard !choosingFile, canSign, let engine, let ipa else { return }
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

        let request = SigningRequest(engine: engine, ipa: ipa, credentials: credentials, bundleID: bundleID, originalBundleID: originalBundleID,
                                     output: output, removeUnsupportedAppGroups: UserDefaults.standard.bool(forKey: SigningPreferences.removeUnsupportedAppGroups))
        failure = nil
        signedFile = nil
        linkShare.stop()
        appsPublish.cancel()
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
