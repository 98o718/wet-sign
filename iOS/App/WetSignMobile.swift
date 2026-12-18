import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct WetSignMobile: App {
    var body: some Scene {
        WindowGroup { RootTabs() }
    }
}

private enum RootTab {
    case sign, library, apps
}

private struct RootTabs: View {
    @StateObject private var model = WetSignModel()
    @State private var selection: RootTab = .sign

    var body: some View {
        TabView(selection: $selection) {
            SignScreen(model: model)
                .tabItem { Label("Sign", systemImage: "signature") }
                .tag(RootTab.sign)
            LibraryScreen(model: model, selection: $selection)
                .tabItem { Label("Library", systemImage: "archivebox") }
                .tag(RootTab.library)
            AppsScreen(model: model, selection: $selection)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(RootTab.apps)
        }
        .tint(SigningTheme.ink)
        .onOpenURL { url in
            selection = .sign
            model.openIPA(url)
        }
        .onChange(of: model.locked) { locked in
            if !locked { Task { await model.drainPendingOpenIPA() } }
        }
    }
}

private enum SignSheet: Identifiable {
    case ipa, settings, profiles
    var id: Self { self }
}

/// The one Install button used by Library and Apps rows.
private struct InstallButton: View {
    var accessibilityText: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Install")
        }
        .buttonStyle(SigningButtonStyle())
        .accessibilityLabel(accessibilityText ?? "Install")
    }
}

/// Glass snackbar matching the desktop plaque: tinted glass bar, icon
/// tile on the left, dismiss tile on the right.
private struct GlassToastView: View {
    let toast: ViewToast
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            SigningGlyph(
                symbol: toast.error ? "exclamationmark" : "checkmark",
                size: 32,
                foreground: toast.error ? SigningTheme.error : SigningTheme.success,
                fill: toast.error ? SigningTheme.errorFill : Color.white)
            Text(toast.message)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                SigningGlyph(symbol: "xmark", size: 28, foreground: SigningTheme.ink, fill: SigningTheme.surface)
            }
            .accessibilityLabel("Dismiss")
        }
        .foregroundStyle(SigningTheme.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mobileButtonGlass(
            tint: toast.error ? SigningTheme.error.opacity(0.14) : SigningTheme.success.opacity(0.14),
            enabled: true,
            pressed: false,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(SigningTheme.line.opacity(0.5))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.10), radius: 12, x: 0, y: 4)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

private struct SignScreen: View {
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @ObservedObject var model: WetSignModel
    @State private var sheet: SignSheet?
    @State private var editBundleID = false
    @State private var copiedLink = false
    @FocusState private var editingIdentifier: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum ScrollTarget { case feedback, result }

    var body: some View {
      NavigationStack {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 690 && !typeSize.isAccessibilitySize
            ScrollViewReader { scroll in
                ScrollView {
                    workspace(wide: wide)
                        .foregroundStyle(SigningTheme.text)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, 24)
                        .frame(maxWidth: 850)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.result?.url) { result in
                    guard result != nil else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                        scroll.scrollTo(ScrollTarget.result, anchor: .bottom)
                    }
                }
                .onChange(of: model.error) { error in
                    guard error != nil else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                        scroll.scrollTo(ScrollTarget.feedback, anchor: .top)
                    }
                }
                .onChange(of: model.shareLink) { _ in copiedLink = false }
                .mobileActionBar {
                    if model.ipa != nil { actionBar(wide: wide) }
                }
            }
        }
        .background(SigningTheme.canvas.ignoresSafeArea())
        .tint(SigningTheme.ink)
        .task { await model.load() }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                GlassToastView(toast: toast) { model.dismissToast() }
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.toast?.id)
        .task(id: model.toast?.id) {
            guard let toast = model.toast else { return }
            try? await Task.sleep(for: .seconds(toast.error ? 6 : 3.5))
            guard !Task.isCancelled, model.toast?.id == toast.id else { return }
            model.dismissToast()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .ipa:
                SigningFilePicker { url in Task { await model.importIPA(url) } }
            case .settings:
                SigningSettings(model: model).tint(SigningTheme.ink)
            case .profiles:
                ProvisioningProfilesView(model: model).tint(SigningTheme.ink)
            }
        }
        .navigationTitle("Sign")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: openSettings) {
                    Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .disabled(model.locked)
            }
        }
      }
    }

    private func workspace(wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))

        return VStack(alignment: .leading, spacing: 16) {
            feedback.id(ScrollTarget.feedback)
            layout {
                packagePanel
                    .frame(maxWidth: .infinity)
                setupPanel(wide: wide)
                    .frame(maxWidth: wide ? 300 : .infinity)
            }
            if let result = model.result { resultPanel(result, wide: wide).id(ScrollTarget.result) }
            if let status = model.installStatus {
                SigningNotice(message: status)
            } else {
                Label("Signing happens on this device.", systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if let error = model.error {
            SigningNotice(message: error, isError: true)
        }
    }

    private var packagePanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            sectionTitle("App file")
            Button {
                editingIdentifier = false
                sheet = .ipa
            } label: {
                fileTile
            }
            .buttonStyle(MobileGlassButtonStyle(shape: RoundedRectangle(cornerRadius: 13), tint: SigningTheme.ink.opacity(0.14)))
            .accessibilityLabel(model.ipa.map { "Replace IPA, currently \($0.url.lastPathComponent)" } ?? "Choose IPA")
            .accessibilityValue(model.ipa == nil ? (model.busy ?? "") : "")
            .disabled(model.locked)

            bundleIDPanel
                .disabled(model.ipa == nil || model.locked)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .signingSurface()
    }

    private var fileTile: some View {
        let ipa = model.ipa
        let busy = ipa == nil ? model.busy : nil

        return HStack(spacing: 11) {
            AppIcon(data: ipa?.icon, size: 42, fallbackSymbol: ipa == nil ? "doc.badge.plus" : "doc.zipper")
                .opacity(busy == nil ? 1 : 0)
                .overlay {
                    if busy != nil {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(ipa?.url.lastPathComponent ?? "Choose IPA")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(busy ?? (ipa == nil ? "Browse the Files app" : "Replace IPA"))
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bundleIDPanel: some View {
        let original = model.ipa?.bundleID
        let resolution = try? BundleID.signingResolution(entered: model.bundleID, original: original, prefix: prefix)
        let identifier = resolution?.override?.value ?? model.bundleID
        let addedPrefix = resolution?.addedPrefix

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if editBundleID { editingIdentifier = false }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { editBundleID.toggle() }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bundle ID")
                            .font(.subheadline.weight(.semibold))
                        if !editBundleID {
                            Text(identifier.isEmpty ? (original ?? "Keep original") : identifier)
                                .font(.footnote)
                                .foregroundStyle(SigningTheme.muted)
                                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: editBundleID ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 48)
            }
            .buttonStyle(MobileGlassButtonStyle(shape: RoundedRectangle(cornerRadius: 13)))
            .accessibilityHint(editBundleID ? "Collapse Bundle ID editor" : "Expand Bundle ID editor")

            if editBundleID, let original {
                HStack(spacing: 0) {
                    if let addedPrefix {
                        Text(addedPrefix)
                            .fontWeight(.semibold)
                            .foregroundStyle(SigningTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityHidden(true)
                    }
                    TextField("Bundle ID", text: $model.bundleID,
                              prompt: Text(original).signingPlaceholder())
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.plain)
                        .focused($editingIdentifier)
                        .submitLabel(.done)
                        .onSubmit { editingIdentifier = false }
                        .frame(minWidth: 74)
                        .accessibilityLabel("Bundle ID")
                        .accessibilityHint(addedPrefix.map { "Automatically starts with \($0)" } ?? "")
                }
                .font(.body)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 48)
                .signingSurface(radius: SigningTheme.controlRadius, fill: SigningTheme.input)
                if addedPrefix != nil {
                    Text("Prefix applied")
                        .font(.footnote)
                        .foregroundStyle(SigningTheme.ink)
                }
            }
        }
    }

    private func setupPanel(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Signing credentials")
            if let message = model.keychainStatus {
                SigningNotice(message: message, isError: true)
            }
            VStack(alignment: .leading, spacing: 7) {
                credentialStatus("Certificate", file: model.credentials.certificate)
                profilesStatus
            }
            // In the stretched wide panel, pin the button to the bottom
            // instead of leaving empty space below it.
            if wide { Spacer(minLength: 12) }
            Button(action: openSettings) {
                Label(
                    model.credentials.isComplete ? "Manage credentials" : "Add credentials",
                    systemImage: "key"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SigningButtonStyle())
            .disabled(model.locked)
            if !model.credentials.isComplete {
                Text("A certificate signs the app. The provisioning profile must cover its final Bundle ID.")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .signingSurface()
    }

    private var profilesStatus: some View {
        let selected = selectedProvisioningProfile(model: model, prefix: prefix)
        let detail: String = {
            guard model.ipa != nil else { return "Select an IPA to choose a profile" }
            if let selected { return "Main app: \(selected.name)" }
            if model.credentials.profiles.isEmpty { return "Add a provisioning profile" }
            if (try? BundleID.signingResolution(entered: model.bundleID, original: model.ipa?.bundleID, prefix: prefix)) == nil {
                return "Check the Bundle ID and prefix"
            }
            return "No matching valid profile"
        }()
        return Button {
            editingIdentifier = false
            sheet = .profiles
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: model.credentials.profiles.isEmpty ? "circle.dashed" : "checkmark.circle.fill")
                    .foregroundStyle(model.credentials.profiles.isEmpty ? SigningTheme.muted : SigningTheme.success)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Provisioning profiles · \(model.credentials.profiles.count)")
                        .foregroundStyle(SigningTheme.text)
                    Text(detail)
                        .foregroundStyle(model.ipa != nil && selected == nil && !model.credentials.profiles.isEmpty
                                         ? SigningTheme.error : SigningTheme.muted)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Text("Manage")
                    .foregroundStyle(SigningTheme.ink)
                Image(systemName: "chevron.right")
                    .foregroundStyle(SigningTheme.muted)
                    .accessibilityHidden(true)
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.locked)
        .accessibilityHint("Manage provisioning profiles")
    }

    private func credentialStatus(_ title: String, file: CredentialFile?) -> some View {
        let icon = Image(systemName: file == nil ? "circle.dashed" : "checkmark.circle.fill")
            .foregroundStyle(file == nil ? SigningTheme.muted : SigningTheme.success)
            .accessibilityHidden(true)
        let value = Text(file?.name ?? "Required")
            .foregroundStyle(SigningTheme.muted)
            .lineLimit(1)
            .truncationMode(.middle)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        icon
                        Text(title).foregroundStyle(SigningTheme.text)
                    }
                    value
                }
            } else {
                HStack(spacing: 8) {
                    icon
                    Text(title)
                        .foregroundStyle(SigningTheme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    value.layoutPriority(file == nil ? 1 : 0)
                }
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }

    /// Share-link or Add-to-Apps upload in progress, if any.
    private var uploadFraction: Double? {
        if model.sharing { return model.shareProgress ?? 0 }
        if model.publishing { return model.publishProgress }
        return nil
    }

    @ViewBuilder private func resultPanel(_ ipa: MobileIPA, wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 24))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))

        let content = VStack(alignment: .leading, spacing: 16) {
            layout {
                HStack(spacing: 12) {
                    SigningGlyph(symbol: "checkmark", foreground: SigningTheme.success, fill: SigningTheme.surface)
                    VStack(alignment: .leading, spacing: 5) {
                        sectionTitle("Signed IPA")
                            .foregroundStyle(SigningTheme.success)
                        Text(uploadFraction.map { "Uploading… \(Int($0 * 100))%" } ?? ipa.url.lastPathComponent)
                            .font(.footnote)
                            .foregroundStyle(SigningTheme.muted)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { resultActions(ipa, spaced: !wide) }
                    VStack(alignment: .leading, spacing: 12) { resultActions(ipa) }
                }
            }
            if let fraction = uploadFraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(SigningTheme.ink)
                    .animation(.easeOut(duration: 0.25), value: fraction)
                    .accessibilityLabel("Upload progress")
                    .accessibilityValue("\(Int(fraction * 100)) percent")
            }
            if let url = model.shareLink {
                liveLinkPanel(url)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)

        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(SigningTheme.success.opacity(0.14)),
                                in: RoundedRectangle(cornerRadius: SigningTheme.panelRadius))
        } else {
            content.signingSurface(fill: SigningTheme.successFill)
        }
    }

    @ViewBuilder private func resultActions(_ ipa: MobileIPA, spaced: Bool = false) -> some View {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let installing = model.installing
        // Uniform 192pt buttons when stacked on iPad. The width goes on
        // the label inside the button style (a frame outside only
        // centers the capsule), adjusted for the style's horizontal
        // padding: secondary 14pt per side, quiet 8pt per side. On
        // iPhone the labels already stretch to the full width.
        let secondaryWidth: CGFloat? = isPhone ? nil : 164
        let quietWidth: CGFloat? = isPhone ? nil : 176

        ShareLink(item: ipa.url, preview: SharePreview(ipa.url.lastPathComponent)) {
            Label("Share IPA", systemImage: "square.and.arrow.up")
                .frame(width: secondaryWidth)
                .frame(maxWidth: isPhone ? .infinity : nil)
        }
        .buttonStyle(SigningButtonStyle())
        if model.canShareLink {
            if model.sharing {
                Button(role: .destructive) { model.stopSharing() } label: {
                    Label("Cancel", systemImage: "xmark")
                        .frame(width: quietWidth)
                        .frame(maxWidth: isPhone ? .infinity : nil)
                }
                .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
            } else {
                Button { model.shareViaServer() } label: {
                    Label("Share Link", systemImage: "link")
                        .frame(width: secondaryWidth)
                .frame(maxWidth: isPhone ? .infinity : nil)
                }
                .buttonStyle(SigningButtonStyle())
                .disabled(model.locked)
            }
            if model.publishing {
                Button(role: .destructive) { model.cancelPublish() } label: {
                    Label("Cancel", systemImage: "xmark")
                        .frame(width: quietWidth)
                        .frame(maxWidth: isPhone ? .infinity : nil)
                }
                .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
            } else {
                Button { model.publishToApps() } label: {
                    Label("Add to Apps", systemImage: "plus.app")
                        .frame(width: secondaryWidth)
                .frame(maxWidth: isPhone ? .infinity : nil)
                }
                .buttonStyle(SigningButtonStyle())
                .disabled(model.locked)
            }
        }
        if spaced && !isPhone { Spacer(minLength: 0) }
        Button(role: installing ? .destructive : nil) {
            if installing {
                model.stopInstall()
            } else {
                editingIdentifier = false
                Task { await model.sign() }
            }
        } label: {
            Label("Sign Again", systemImage: "arrow.clockwise")
                .frame(width: isPhone ? nil : quietWidth)
                .frame(maxWidth: isPhone ? .infinity : nil)
                .opacity(installing ? 0 : 1)
                .overlay {
                    if installing {
                        Label("Cancel", systemImage: "xmark")
                            .frame(width: isPhone ? nil : quietWidth)
                .frame(maxWidth: isPhone ? .infinity : nil)
                    }
                }
        }
        .buttonStyle(SigningButtonStyle(appearance: isPhone ? .secondary : .quiet, destructive: installing))
        .layoutPriority(isPhone ? 1 : 0)
        .accessibilityLabel(installing ? "Cancel transfer" : "Sign Again")
        .disabled(!installing && (model.locked || !model.credentials.isComplete))
    }

    /// Live install link for the current result, with the same glass
    /// Copy / Send / Stop controls as the Library panel.
    private func liveLinkPanel(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SigningGlyph(symbol: "link", size: 32, foreground: SigningTheme.success, fill: SigningTheme.surface)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Install link")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SigningTheme.success)
                    Text(url.absoluteString)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(SigningTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    signCopyButton(url)
                    signSendButton(url)
                    Spacer(minLength: 0)
                    signStopButton()
                }
                VStack(alignment: .leading, spacing: 10) {
                    signCopyButton(url)
                    signSendButton(url)
                    signStopButton()
                }
            }
        }
        .padding(12)
        .signingSurface(fill: SigningTheme.successFill)
    }

    private func signCopyButton(_ url: URL) -> some View {
        Button { copyLink(url) } label: {
            HStack(spacing: 7) {
                Image(systemName: copiedLink ? "checkmark" : "doc.on.doc")
                Text(copiedLink ? "Copied" : "Copy").lineLimit(1)
            }
        }
        .buttonStyle(SigningButtonStyle())
    }

    private func signSendButton(_ url: URL) -> some View {
        ShareLink(item: url) {
            HStack(spacing: 7) {
                Image(systemName: "square.and.arrow.up")
                Text("Send").lineLimit(1)
            }
        }
        .buttonStyle(SigningButtonStyle())
    }

    private func signStopButton() -> some View {
        Button(role: .destructive) {
            model.removeShareLink()
            model.showToast("Install link stopped.")
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "stop.fill")
                Text("Stop").lineLimit(1)
            }
        }
        .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
    }

    private func copyLink(_ url: URL) {
        UIPasteboard.general.string = url.absoluteString
        copiedLink = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copiedLink = false
        }
    }

    private func actionBar(wide: Bool) -> some View {
        MobilePrimaryAction(alignment: wide ? .trailing : .center, action: runPrimaryAction) {
            if let busy = model.busy {
                progressLabel(busy)
            } else if model.installing {
                progressLabel("Installing…")
            } else if model.result != nil {
                Label("Install", systemImage: "arrow.down.to.line")
            } else if model.credentials.isComplete {
                Label("Sign IPA", systemImage: "signature")
            } else {
                Label("Set Up Signing", systemImage: "key")
            }
        }
        .disabled(model.locked)
    }

    private func openSettings() {
        editingIdentifier = false
        sheet = .settings
    }

    private func runPrimaryAction() {
        editingIdentifier = false
        if model.result != nil {
            model.install()
        } else if model.credentials.isComplete {
            Task { await model.sign() }
        } else {
            openSettings()
        }
    }
}

private struct LibraryScreen: View {
    @ObservedObject var model: WetSignModel
    @Binding var selection: RootTab
    @StateObject private var library = LibraryModel()
    @State private var confirmation: Confirmation?
    @State private var copiedLink = false
    @State private var showSettings = false

    private enum Confirmation {
        case delete(StoredSignedIPA)
        case clearAll
    }

    var body: some View {
        NavigationStack {
            content
                .background(SigningTheme.canvas.ignoresSafeArea())
                .navigationTitle("Library")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await library.load() } } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .disabled(library.loading)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { showSettings = true } label: {
                            Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                        }
                        .disabled(model.locked)
                    }
                }
                .sheet(isPresented: $showSettings) {
                    SigningSettings(model: model).tint(SigningTheme.ink)
                }
                .onAppear { Task { await library.load() } }
                .refreshable { await library.load() }
                .alert("Delete signed IPAs?", isPresented: Binding(
                    get: { confirmation != nil },
                    set: { if !$0 { confirmation = nil } }
                )) {
                    switch confirmation {
                    case .delete(let item):
                        Button("Delete", role: .destructive) {
                            if !model.locked { library.remove(item) }
                        }
                    case .clearAll:
                        Button("Delete All", role: .destructive) {
                            if !model.locked { Task { await library.removeAll() } }
                        }
                    case nil:
                        EmptyView()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    switch confirmation {
                    case .delete(let item):
                        Text("\(item.url.lastPathComponent) will be removed from this device. You can sign the app again anytime.")
                    case .clearAll:
                        Text("All \(library.items.count) signed IPAs (\(ByteCountFormatter.string(fromByteCount: library.totalSize, countStyle: .file))) will be removed from this device. You can sign them again anytime.")
                    case nil:
                        Text("")
                    }
                }
                .overlay(alignment: .bottom) {
                    toastView
                }
                .animation(.easeOut(duration: 0.25), value: library.toast?.id)
                .task(id: library.toast?.id) {
                    guard let toast = library.toast else { return }
                    try? await Task.sleep(for: .seconds(toast.error ? 6 : 3.5))
                    guard !Task.isCancelled, library.toast?.id == toast.id else { return }
                    library.dismissToast()
                }
                .onChange(of: library.liveLink?.url) { _ in copiedLink = false }
        }
    }

    private var content: some View {
        listOrEmpty
    }

    @ViewBuilder private var toastView: some View {
        if let toast = library.toast {
            GlassToastView(toast: toast) { library.dismissToast() }
        }
    }

    @ViewBuilder private var listOrEmpty: some View {
        if library.items.isEmpty && library.loading {
            ProgressView("Loading signed apps…")
        } else if library.items.isEmpty {
            emptyState
        } else {
            List {
                ForEach(sections, id: \.title) { section in
                    Section {
                        ForEach(section.items) { item in
                            row(item)
                        }
                    } header: {
                        Text(section.title)
                    }
                }
                Section {} footer: {
                    Text(summaryText)
                }
                Section {
                    Button(role: .destructive) { confirmation = .clearAll } label: {
                        HStack {
                            Spacer()
                            Label("Clear All", systemImage: "trash")
                                .foregroundStyle(SigningTheme.error)
                            Spacer()
                        }
                    }
                    .disabled(model.locked || library.publishing != nil || library.sharing != nil)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    private var summaryText: String {
        let size = ByteCountFormatter.string(fromByteCount: library.totalSize, countStyle: .file)
        return library.items.count == 1
            ? "1 signed IPA · \(size) total"
            : "\(library.items.count) signed IPAs · \(size) total"
    }

    /// Items grouped by calendar day, newest day first.
    private var sections: [(title: String, items: [StoredSignedIPA])] {
        let grouped = Dictionary(grouping: library.items) {
            $0.modified.map { Calendar.current.startOfDay(for: $0) }
        }
        return grouped.keys
            .sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) }
            .map { day in
                (title: day?.formatted(date: .complete, time: .omitted) ?? "Unknown date",
                 items: grouped[day] ?? [])
            }
    }

    private func row(_ item: StoredSignedIPA) -> some View {
        let progress = uploadProgress(for: item)
        return VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 12) {
            AppIcon(data: item.icon, size: 48, fallbackSymbol: "doc.zipper")
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(progress.map { "Uploading… \($0 < 1 ? Int($0 * 100) : 100)%" } ?? metaLine(item))
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                    .lineLimit(1)
                if let bundleID = item.bundleID {
                    Text(bundleID)
                        .font(.caption)
                        .foregroundStyle(SigningTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 6)
            if progress != nil {
                Button("Cancel") { cancelUpload(for: item) }
                    .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
            } else {
                InstallButton { install(item) }
                    .disabled(model.locked)
            }
        }
        if let progress {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(SigningTheme.ink)
                .animation(.easeOut(duration: 0.25), value: progress)
                .accessibilityLabel("Upload progress")
                .accessibilityValue("\(Int(progress * 100)) percent")
        }
        if let liveLink = library.liveLink, liveLink.itemURL == item.url {
            liveLinkPanel(liveLink)
        }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .contextMenu {
            Button { install(item) } label: {
                Label("Install", systemImage: "arrow.down.to.line")
            }
            Button { resign(item) } label: {
                Label("Resign", systemImage: "signature")
            }
            .disabled(library.publishing != nil || library.sharing != nil)
            if library.canPublish {
                Button { library.publish(item) } label: {
                    Label("Add to Apps", systemImage: "plus.app")
                }
                .disabled(library.publishing != nil || library.sharing != nil)
            }
            if let liveLink = library.liveLink, liveLink.itemURL == item.url {
                Button(role: .destructive) { library.stopShareLink() } label: {
                    Label("Stop Link", systemImage: "stop.fill")
                }
            } else if library.canShareLink {
                Button { library.share(item) } label: {
                    Label("Share Link", systemImage: "link")
                }
                .disabled(library.publishing != nil || library.sharing != nil)
            }
            ShareLink(item: item.url, preview: SharePreview(item.url.lastPathComponent)) {
                Label("Share IPA", systemImage: "square.and.arrow.up")
            }
            if let bundleID = item.bundleID {
                Button {
                    UIPasteboard.general.string = bundleID
                } label: {
                    Label("Copy Bundle ID", systemImage: "doc.on.doc")
                }
            }
            Button(role: .destructive) { confirmation = .delete(item) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .disabled(model.locked)
    }

    private func metaLine(_ item: StoredSignedIPA) -> String {
        var parts: [String] = []
        if let version = item.version { parts.append(version) }
        parts.append(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    private func uploadProgress(for item: StoredSignedIPA) -> Double? {
        if library.publishing?.url == item.url { return library.publishProgress }
        if library.sharing?.url == item.url { return library.shareProgress }
        return nil
    }

    private func cancelUpload(for item: StoredSignedIPA) {
        if library.publishing?.url == item.url {
            library.cancelPublish()
        } else if library.sharing?.url == item.url {
            library.cancelShare()
        }
    }

    private func liveLinkPanel(_ liveLink: LibraryModel.LiveLink) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SigningGlyph(symbol: "link", size: 32, foreground: SigningTheme.success, fill: SigningTheme.surface)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Install link")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SigningTheme.success)
                    Text(liveLink.url.absoluteString)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(SigningTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
            }
            // Glass buttons like elsewhere in the app. Short titles and
            // HStack content keep them on one line; ViewThatFits stacks
            // them when they genuinely do not fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    copyLinkButton(liveLink.url)
                    sendLinkButton(liveLink.url)
                    Spacer(minLength: 0)
                    stopLinkButton()
                }
                VStack(alignment: .leading, spacing: 10) {
                    copyLinkButton(liveLink.url)
                    sendLinkButton(liveLink.url)
                    stopLinkButton()
                }
            }
        }
        .padding(12)
        .signingSurface(fill: SigningTheme.successFill)
    }

    private func copyLinkButton(_ url: URL) -> some View {
        Button { copyLink(url) } label: {
            HStack(spacing: 7) {
                Image(systemName: copiedLink ? "checkmark" : "doc.on.doc")
                Text(copiedLink ? "Copied" : "Copy").lineLimit(1)
            }
        }
        .buttonStyle(SigningButtonStyle())
    }

    private func sendLinkButton(_ url: URL) -> some View {
        ShareLink(item: url) {
            HStack(spacing: 7) {
                Image(systemName: "square.and.arrow.up")
                Text("Send").lineLimit(1)
            }
        }
        .buttonStyle(SigningButtonStyle())
    }

    private func stopLinkButton() -> some View {
        Button(role: .destructive) { library.stopShareLink() } label: {
            HStack(spacing: 7) {
                Image(systemName: "stop.fill")
                Text("Stop").lineLimit(1)
            }
        }
        .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
    }

    private func copyLink(_ url: URL) {
        UIPasteboard.general.string = url.absoluteString
        copiedLink = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copiedLink = false
        }
    }

    /// Loads the stored file as the Sign screen's source and, when signing
    /// credentials are ready, signs it again right away.
    private func resign(_ item: StoredSignedIPA) {
        Task {
            await model.importIPA(item.url)
            selection = .sign
            if model.credentials.isComplete, model.ipa != nil {
                await model.sign()
            }
        }
    }

    private func install(_ item: StoredSignedIPA) {
        Task {
            if await model.adoptSignedFile(item.url) { selection = .sign }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            SigningGlyph(symbol: "tray", fill: SigningTheme.surface)
            Text("No signed apps yet")
                .font(.headline)
                .foregroundStyle(SigningTheme.muted)
            Text("Signed IPAs are stored here on this device. Long-press a file to install, share, or delete it.")
                .font(.footnote)
                .foregroundStyle(SigningTheme.muted)
                .multilineTextAlignment(.center)
            Button { selection = .sign } label: {
                Label("Sign an IPA", systemImage: "signature")
            }
            .buttonStyle(SigningButtonStyle())
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AppsScreen: View {
    @ObservedObject var model: WetSignModel
    @Binding var selection: RootTab
    @StateObject private var apps = AppsModel()
    @State private var showSettings = false
    @State private var pickingIPA = false
    @State private var deleting: ServerApp?
    @State private var resignTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            content
                .background(SigningTheme.canvas.ignoresSafeArea())
                .navigationTitle("Apps")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await apps.load() } } label: {
                            Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                        }
                        .disabled(apps.loading || apps.serverURL == nil)
                    }
                    if apps.isOwner {
                        ToolbarItem(placement: .primaryAction) {
                            Button { pickingIPA = true } label: {
                                Label("Add App", systemImage: "plus").labelStyle(.iconOnly)
                            }
                            .disabled(apps.uploading)
                        }
                    }
                    // Last, so Settings stays at the trailing edge on
                    // every tab instead of jumping between screens.
                    ToolbarItem(placement: .primaryAction) {
                        Button { showSettings = true } label: {
                            Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                        }
                    }
                }
                .refreshable { await apps.load() }
                .task { await apps.load() }
                .onChange(of: showSettings) { showing in
                    if !showing { Task { await apps.load() } }
                }
                .sheet(isPresented: $showSettings) {
                    SigningSettings(model: model).tint(SigningTheme.ink)
                }
                .sheet(isPresented: $pickingIPA) {
                    SigningFilePicker { url in apps.startUpload(url) }
                }
                .alert("Remove this app?", isPresented: Binding(
                    get: { deleting != nil },
                    set: { if !$0 { deleting = nil } }
                )) {
                    Button("Remove", role: .destructive) {
                        if let app = deleting { apps.remove(app) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Its install link will stop working for everyone.")
                }
        }
        .tint(SigningTheme.ink)
    }

    private var content: some View {
        VStack(spacing: 14) {
            if apps.uploading {
                uploadCard
            }
            if let downloadingName = apps.downloadingName {
                downloadCard(downloadingName)
            }
            if let error = apps.resignError {
                SigningNotice(message: error, isError: true)
                    .padding(.horizontal, 20)
            }
            if let error = apps.uploadError {
                SigningNotice(message: error, isError: true)
                    .padding(.horizontal, 20)
            }
            if let error = apps.removeError {
                SigningNotice(message: error, isError: true)
                    .padding(.horizontal, 20)
            }
            listOrEmpty
        }
    }

    private var uploadCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SigningGlyph(symbol: "arrow.up.doc", fill: SigningTheme.surface)
                VStack(alignment: .leading, spacing: 2) {
                    Text(apps.uploadName ?? "Preparing…")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Uploading to Apps… \(Int(apps.uploadProgress * 100))%")
                        .font(.footnote)
                        .foregroundStyle(SigningTheme.muted)
                }
                Spacer(minLength: 0)
                Button("Cancel") { apps.cancelUpload() }
                    .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(SigningTheme.line)
                    Capsule().fill(SigningTheme.ink)
                        .frame(width: max(8, geometry.size.width * apps.uploadProgress))
                }
            }
            .frame(height: 7)
            .animation(.easeOut(duration: 0.25), value: apps.uploadProgress)
            .accessibilityLabel("Upload progress")
            .accessibilityValue("\(Int(apps.uploadProgress * 100)) percent")
        }
        .padding(16)
        .signingSurface()
        .padding(.horizontal, 20)
    }

    private func downloadCard(_ name: String) -> some View {
        HStack(spacing: 10) {
            SigningGlyph(symbol: "arrow.down.doc", fill: SigningTheme.surface)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Downloading to re-sign…")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
            }
            Spacer(minLength: 0)
            ProgressView().controlSize(.small)
            Button("Cancel") { resignTask?.cancel() }
                .buttonStyle(SigningButtonStyle(appearance: .quiet, destructive: true))
        }
        .padding(16)
        .signingSurface()
        .padding(.horizontal, 20)
    }

    /// Downloads the stored app, loads it as the Sign screen's source
    /// and, when signing credentials are ready, signs it again right
    /// away — the same flow as Resign in the Library.
    private func resign(_ app: ServerApp) {
        guard resignTask == nil else { return }
        resignTask = Task {
            defer { resignTask = nil }
            guard let url = await apps.downloadForResign(app) else { return }
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            await model.importIPA(url)
            selection = .sign
            if model.credentials.isComplete, model.ipa != nil {
                await model.sign()
            }
        }
    }

    @ViewBuilder private var listOrEmpty: some View {
        if apps.serverURL == nil {
            emptyState(icon: "server.rack", title: "No link server configured",
                       detail: "Add a server in Settings or paste a configuration profile.",
                       actionTitle: "Open Settings") { showSettings = true }
        } else if apps.apps.isEmpty && apps.loading {
            ProgressView("Loading apps…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = apps.loadError, apps.apps.isEmpty {
            emptyState(icon: "exclamationmark.circle", title: "Could not load apps", detail: error,
                       actionTitle: "Retry") { Task { await apps.load() } }
        } else if apps.apps.isEmpty {
            emptyState(icon: "square.grid.2x2", title: "No apps yet",
                       detail: apps.isOwner
                           ? "Tap + to upload a signed IPA. Apps stay available until you remove them."
                           : "The owner has not published any apps yet.",
                       actionTitle: apps.isOwner ? "Add App" : nil) { pickingIPA = true }
        } else {
            List {
                if let status = apps.installStatus {
                    Text(status).font(.footnote).foregroundStyle(SigningTheme.muted)
                }
                ForEach(apps.apps) { app in
                    row(app)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    private func row(_ app: ServerApp) -> some View {
        HStack(spacing: 10) {
            appIcon(app)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(app.version) · \(ByteCountFormatter.string(fromByteCount: Int64(app.size), countStyle: .file))")
                    .font(.footnote)
                    .foregroundStyle(SigningTheme.muted)
                    .lineLimit(1)
                Text(app.bundleID)
                    .font(.caption)
                    .foregroundStyle(SigningTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 6)
            InstallButton(accessibilityText: "Install \(app.name)") { apps.install(app) }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .contextMenu {
            Button { apps.install(app) } label: {
                Label("Install", systemImage: "arrow.down.to.line")
            }
            Button { resign(app) } label: {
                Label("Resign", systemImage: "signature")
            }
            .disabled(apps.downloadingName != nil || model.locked)
            if let url = apps.pageURL(app) {
                ShareLink(item: url) {
                    Label("Share Link", systemImage: "square.and.arrow.up")
                }
            }
            Button {
                UIPasteboard.general.string = app.bundleID
            } label: {
                Label("Copy Bundle ID", systemImage: "doc.on.doc")
            }
            if apps.isOwner {
                Button(role: .destructive) { deleting = app } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder private func appIcon(_ app: ServerApp) -> some View {
        if let iconURL = apps.iconURL(app) {
            AsyncImage(url: iconURL) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                RoundedRectangle(cornerRadius: 11).fill(SigningTheme.tint)
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 11))
        } else {
            SigningGlyph(symbol: "app.badge", size: 48, fill: SigningTheme.surface)
        }
    }

    private func emptyState(icon: String, title: String, detail: String,
                            actionTitle: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            SigningGlyph(symbol: icon, size: 52, fill: SigningTheme.surface)
            Text(title).font(.headline)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(SigningTheme.muted)
                .multilineTextAlignment(.center)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(SigningButtonStyle())
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MobileGlassButtonStyle<Outline: InsettableShape>: ButtonStyle {
    let shape: Outline
    var tint: Color? = nil
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? SigningTheme.ink : SigningTheme.muted)
            .mobileButtonGlass(tint: tint, enabled: enabled, pressed: configuration.isPressed, in: shape)
    }
}

private func sectionTitle(_ title: String) -> some View {
    Text(title)
        .font(.system(.title3, design: .serif, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
}

private func progressLabel(_ title: String) -> some View {
    HStack(spacing: 9) {
        ProgressView().controlSize(.small).accessibilityHidden(true)
        Text(title)
    }
    .accessibilityElement(children: .combine)
}

private struct MobilePrimaryAction<Label: View>: View {
    var alignment: Alignment = .center
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .font(.body.weight(.semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(minWidth: 194, minHeight: 54)
        }
        .buttonStyle(MobileGlassButtonStyle(shape: Capsule(), tint: SigningTheme.ink.opacity(0.24)))
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: 850, alignment: alignment)
        .frame(maxWidth: .infinity)
    }
}

private extension View {
    @ViewBuilder
    func mobileActionBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: .bottom, spacing: 0, content: bar)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                bar().background(.regularMaterial)
            }
        }
    }
}

private enum CredentialSelection: Identifiable {
    case certificate, profile
    var id: Self { self }
}

private struct SigningSettings: View {
    @AppStorage(SigningPreferences.removeUnsupportedAppGroups) private var removeUnsupportedAppGroups = false
    @ObservedObject var model: WetSignModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @State private var selection: CredentialSelection?
    @State private var removeCredentials = false
    @State private var managingProfiles = false
    @State private var serverDraft = ""
    @State private var tokenDraft = ""
    @State private var readDraft = ""
    @State private var profileDraft = ""
    @State private var profileStatus: String?
    @State private var profileFailed = false

    private var validServer: Bool {
        serverDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || LinkServerSettings.normalized(serverDraft) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let error = model.keychainStatus {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(SigningTheme.error)
                    }
                }
                credentialsSection
                prefixSection
                Section {
                    Toggle("Remove unsupported App Groups", isOn: $removeUnsupportedAppGroups)
                } footer: {
                    Text("Only groups allowed by each profile are kept. Extensions may lose access to shared data.")
                }
                linkServerSection
                profileSection
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(SigningTheme.canvas.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .disabled(model.locked)
            .onAppear {
                serverDraft = LinkServerSettings.serverURL?.absoluteString ?? ""
                tokenDraft = LinkServerSettings.uploadToken ?? ""
                readDraft = LinkServerSettings.readToken ?? ""
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                saveAction.background(SigningTheme.canvas)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { dismiss() } label: {
                        Label("Close", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                    }
                }
            }
        }
        .sheet(isPresented: $managingProfiles) {
            ProvisioningProfilesView(model: model).tint(SigningTheme.ink)
        }
        .sheet(item: $selection) { kind in
            SigningFilePicker { url in
                Task { await model.importCredential(url, isCertificate: kind == .certificate) }
            }
        }
        .alert("Remove signing credentials?", isPresented: $removeCredentials) {
            Button("Remove", role: .destructive) { Task { await model.forgetSetup() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The certificate, provisioning profiles, and password will be removed from Keychain.")
        }
    }

    private var credentialsSection: some View {
        Section {
            credentialRow("Certificate", file: model.credentials.certificate, formats: ".p12 or .pfx", kind: .certificate)
            Button { managingProfiles = true } label: {
                HStack {
                    Text("Provisioning profiles")
                    Spacer()
                    Text("\(model.credentials.profiles.count)")
                        .foregroundStyle(SigningTheme.muted)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SigningTheme.muted)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            LabeledContent("Password") {
                SecureField("Certificate password", text: $model.credentials.password, prompt: Text("Optional").signingPlaceholder())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Certificate password")
            }
            if model.credentials.isComplete {
                Button("Forget Credentials…", role: .destructive) { removeCredentials = true }
                    .foregroundStyle(SigningTheme.error)
            }
        } header: {
            Text("Signing credentials")
        } footer: {
            Text("Credentials are stored in Keychain when you save or sign.")
                .foregroundStyle(SigningTheme.muted)
        }
    }

    private var prefixSection: some View {
        Section {
            TextField("Bundle ID prefix", text: $prefix, prompt: Text("com.example.").signingPlaceholder())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .font(.body)
                .accessibilityLabel("Bundle ID prefix")
        } header: {
            Text("Bundle ID prefix")
        } footer: {
            if BundleID.normalizedPrefix(prefix) == nil {
                Text("Use a prefix such as com. or com.example.")
                    .foregroundStyle(SigningTheme.error)
            } else {
                Text("Saved automatically. Added before signing when missing from the Bundle ID. Leave blank to turn it off.")
                    .foregroundStyle(SigningTheme.muted)
            }
        }
    }

    private var linkServerSection: some View {
        Section {
            TextField("Link server", text: $serverDraft, prompt: Text("https://share.example.com").signingPlaceholder())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.body)
                .accessibilityLabel("Link server")
            SecureField("Upload token", text: $tokenDraft, prompt: Text("For link sharing").signingPlaceholder())
                .accessibilityLabel("Upload token")
            SecureField("Read token", text: $readDraft, prompt: Text("For browsing and installing").signingPlaceholder())
                .accessibilityLabel("Read token")
            Button("Save Server Settings") {
                LinkServerSettings.serverURL = LinkServerSettings.normalized(serverDraft)
                LinkServerSettings.setUploadToken(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines))
                LinkServerSettings.setReadToken(readDraft.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(!validServer)
        } header: {
            Text("Link server")
        } footer: {
            Text(validServer
                 ? "Used for install manifests, link sharing, and the Apps tab. Required for Install and Share Link."
                 : "Enter a valid https:// address.")
                .foregroundStyle(validServer ? SigningTheme.muted : SigningTheme.error)
        }
    }

    private var profileSection: some View {
        Section {
            Button { copyProfile(includeToken: true) } label: {
                Label("Copy Full Config (with token)", systemImage: "key")
            }
            Button { copyProfile(includeToken: false) } label: {
                Label("Copy Reader Config (no token)", systemImage: "person.2")
            }
            Button { pasteProfile() } label: {
                Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
            }
            TextField("Paste config", text: $profileDraft, prompt: Text("Base64 configuration").signingPlaceholder())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
                .accessibilityLabel("Paste configuration")
            Button("Apply Config") { applyProfile() }
                .disabled(profileDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let profileStatus {
                Text(profileStatus)
                    .font(.footnote)
                    .foregroundStyle(profileFailed ? SigningTheme.error : SigningTheme.success)
            }
        } header: {
            Text("Configuration profile")
        } footer: {
            Text("Full config includes the upload token — keep it private. Reader config lets others browse and install apps without upload access. Applying a profile replaces the current server settings.")
                .foregroundStyle(SigningTheme.muted)
        }
    }

    private func copyProfile(includeToken: Bool) {
        guard let encoded = LinkConfigCodec.export(includeToken: includeToken) else {
            profileStatus = "Could not encode the settings."
            profileFailed = true
            return
        }
        UIPasteboard.general.string = encoded
        profileStatus = includeToken ? "Full config copied." : "Reader config copied."
        profileFailed = false
    }

    private func pasteProfile() {
        guard let raw = UIPasteboard.general.string,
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

    private var saveAction: some View {
        MobilePrimaryAction {
            Task { if await model.saveSetup() { dismiss() } }
        } label: {
            if let busy = model.busy {
                progressLabel(busy)
            } else {
                Text("Save Credentials")
            }
        }
        .disabled(model.locked || !model.credentials.isComplete)
    }

    private func credentialRow(_ title: String, file: CredentialFile?, formats: String, kind: CredentialSelection) -> some View {
        Button {
            selection = kind
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SigningTheme.text)
                    Text(file?.name ?? formats)
                        .font(.footnote)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(SigningTheme.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SigningTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 3)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(file == nil ? "Choose a file" : "Replace this file")
    }
}

@MainActor
private func selectedProvisioningProfile(model: WetSignModel, prefix: String) -> CredentialFile? {
    guard let ipa = model.ipa,
          let resolution = try? BundleID.signingResolution(entered: model.bundleID, original: ipa.bundleID, prefix: prefix) else { return nil }
    return try? model.credentials.profile(for: resolution.override?.value ?? ipa.bundleID)
}

private struct ProvisioningProfilesView: View {
    @ObservedObject var model: WetSignModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @State private var choosingProfile = false

    var body: some View {
        NavigationStack {
            List {
                if let error = model.keychainStatus {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(SigningTheme.error)
                    }
                }
                Section {
                    Button { choosingProfile = true } label: {
                        Label("Add provisioning profile", systemImage: "plus.circle")
                            .frame(minHeight: 44)
                    }
                    if model.credentials.profiles.isEmpty {
                        Text("No profiles added yet.")
                            .foregroundStyle(SigningTheme.muted)
                    }
                    ForEach(model.credentials.profiles, id: \.contents) { profile in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).lineLimit(2).truncationMode(.middle)
                                if profile == selectedProvisioningProfile(model: model, prefix: prefix) {
                                    Text("Selected for main app")
                                        .font(.footnote)
                                        .foregroundStyle(SigningTheme.success)
                                }
                            }
                            Spacer(minLength: 0)
                            Button("Remove", role: .destructive) {
                                model.credentials.profiles.removeAll { $0.contents == profile.contents }
                            }
                            .accessibilityLabel("Remove \(profile.name)")
                        }
                        .frame(minHeight: 44)
                    }
                } footer: {
                    Text("Add profiles for the app and its extensions. Wet Sign matches each by its final Bundle ID. Save changes to keep them in Keychain.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(SigningTheme.canvas.ignoresSafeArea())
            .disabled(model.locked)
            .navigationTitle("Provisioning profiles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { if await model.saveProfiles() { dismiss() } } }
                        .disabled(model.locked)
                }
            }
        }
        .sheet(isPresented: $choosingProfile) {
            SigningFilePicker { url in Task { await model.importCredential(url, isCertificate: false) } }
        }
    }
}

private struct SigningFilePicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onSelection: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // File providers can report different content types for the same extension.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.delegate = context.coordinator
        picker.shouldShowFileExtensions = true
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(dismiss: dismiss, onSelection: onSelection)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let dismiss: DismissAction
        private let onSelection: (URL) -> Void

        init(dismiss: DismissAction, onSelection: @escaping (URL) -> Void) {
            self.dismiss = dismiss
            self.onSelection = onSelection
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onSelection(url) }
            dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            dismiss()
        }
    }
}
