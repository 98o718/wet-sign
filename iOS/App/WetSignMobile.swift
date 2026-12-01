import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct WetSignMobile: App {
    var body: some Scene {
        WindowGroup { SignScreen() }
    }
}

private let ink = Color(red: 0.122, green: 0.251, blue: 0.561)
private let paper = Color(red: 246.0 / 255, green: 235.0 / 255, blue: 216.0 / 255)

private enum SignSheet: Identifiable {
    case ipa, settings
    var id: Self { self }
}

private struct SignScreen: View {
    private static let stamp = UIImage(named: "WetSignStamp") ?? Bundle.main.url(forResource: "WetSignStamp", withExtension: "png")
        .flatMap { UIImage(contentsOfFile: $0.path) }

    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @StateObject private var model = WetSignModel()
    @State private var sheet: SignSheet?
    @State private var editBundleID = false
    @FocusState private var editingIdentifier: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ipaFields

                        if let result = model.result { resultView(result) }
                        if let error = model.error { Text(error).font(.footnote).foregroundStyle(.red) }
                        if let message = model.keychainStatus { Text(message).font(.footnote).foregroundStyle(.secondary) }
                        if let busy = model.busy, model.ipa == nil {
                            progressLabel(busy).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 22)
                    .frame(maxWidth: 510)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                if model.ipa != nil { actionBar }
            }
            .background(paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.light)
        .tint(ink)
        .task { await model.load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .ipa:
                SigningFilePicker { url in Task { await model.importIPA(url) } }
            case .settings:
                SigningSettings(model: model).tint(ink)
            }
        }
    }

    private var header: some View {
        HStack {
            if let stamp = Self.stamp {
                Image(uiImage: stamp).resizable().scaledToFit().frame(width: 88, height: 42)
                    .accessibilityLabel("Wet Sign")
            } else {
                Text("Wet Sign").font(.system(.title2, design: .serif, weight: .bold)).italic().foregroundStyle(ink)
            }
            Spacer()
            Button {
                editingIdentifier = false
                sheet = .settings
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Settings")
            .disabled(model.locked)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 6)
        .frame(maxWidth: 510)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var ipaFields: some View {
        let resolution = model.ipa.flatMap {
            try? BundleID.signingResolution(entered: model.bundleID, original: $0.bundleID, prefix: prefix)
        }
        let addedPrefix = resolution?.addedPrefix

        return VStack(alignment: .leading, spacing: 11) {
            Text("App file").font(.headline).accessibilityAddTraits(.isHeader)
            Button {
                editingIdentifier = false
                sheet = .ipa
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: model.ipa == nil ? "doc.badge.plus" : "doc.zipper")
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.ipa?.url.lastPathComponent ?? "Choose IPA…")
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let ipa = model.ipa, let resolution {
                            bundleIDPreview(resolution.override?.value ?? ipa.bundleID, addedPrefix: addedPrefix)
                                .font(.footnote.monospaced())
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                }
                .padding(15)
                .frame(minHeight: 57)
                .background(.white.opacity(0.33), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(ink.opacity(0.24)) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(ink)
            .disabled(model.locked)

            if let ipa = model.ipa {
                DisclosureGroup(isExpanded: $editBundleID) {
                    HStack(spacing: 0) {
                        if let addedPrefix {
                            Text(addedPrefix).fontWeight(.semibold).foregroundStyle(ink)
                                .lineLimit(1).truncationMode(.middle)
                                .accessibilityHidden(true)
                        }
                        TextField("Bundle ID", text: $model.bundleID, prompt: Text(ipa.bundleID))
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textFieldStyle(.plain)
                            .focused($editingIdentifier)
                            .accessibilityHint(addedPrefix.map { "Automatically starts with \($0)" } ?? "")
                    }
                    .font(.body.monospaced())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.50), in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(ink.opacity(0.22)).allowsHitTesting(false)
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 8) {
                        Text("Bundle ID")
                        if addedPrefix != nil {
                            Text("Prefix added").font(.caption.weight(.semibold)).foregroundStyle(ink)
                        }
                    }
                }
                .font(.subheadline)
                .disabled(model.locked)
            }
        }
    }

    private func bundleIDPreview(_ identifier: String, addedPrefix: String?) -> Text {
        guard let addedPrefix else { return Text(identifier).foregroundColor(.secondary) }
        let prefixText = Text(addedPrefix).fontWeight(.semibold).foregroundColor(ink)
        let remainder = Text(identifier.dropFirst(addedPrefix.count)).foregroundColor(.secondary)
        return Text("\(prefixText)\(remainder)")
    }

    private func resultView(_ ipa: MobileIPA) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack {
                Label("Signed IPA", systemImage: "checkmark.seal").font(.headline)
                Spacer()
                if model.installing {
                    Button("Cancel") { model.stopInstall() }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityLabel("Cancel transfer")
                }
            }
            .frame(minHeight: 44)
            Text(ipa.url.lastPathComponent).font(.subheadline).foregroundStyle(.secondary)
            if let status = model.installStatus {
                Text(status).font(.footnote).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
    }

    private var actionBar: some View {
        VStack(spacing: 8) {
            Divider()
            if let result = model.result {
                HStack {
                    ShareLink(item: result.url, preview: SharePreview(result.url.lastPathComponent)) {
                        Label("Share IPA", systemImage: "square.and.arrow.up")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    Spacer()
                    Button {
                        editingIdentifier = false
                        Task { await model.sign() }
                    } label: {
                        Text("Sign Again").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(model.locked || !model.credentials.isComplete)
                }
                .buttonStyle(.borderless)
                .font(.subheadline.weight(.semibold))
            }
            Button(action: runPrimaryAction) {
                Group {
                    if let busy = model.busy {
                        progressLabel(busy)
                    } else if model.installing {
                        progressLabel("Installing…")
                    } else if model.result != nil {
                        Text("Install")
                    } else {
                        Text(model.credentials.isComplete ? "Sign IPA" : "Set Up Signing")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .controlSize(.large)
            .disabled(model.locked)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .frame(maxWidth: 510)
        .frame(maxWidth: .infinity)
    }

    private func progressLabel(_ title: String) -> some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(title)
        }
        .accessibilityElement(children: .combine)
    }

    private func runPrimaryAction() {
        editingIdentifier = false
        if model.result != nil {
            model.install()
        } else if model.credentials.isComplete {
            Task { await model.sign() }
        } else {
            sheet = .settings
        }
    }
}

private enum CredentialSelection: Identifiable {
    case certificate, profile
    var id: Self { self }
}

private struct SigningSettings: View {
    @ObservedObject var model: WetSignModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BundleID.prefixPreferenceKey) private var prefix = ""
    @State private var selection: CredentialSelection?
    @State private var removeCredentials = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("Certificate", file: model.credentials.certificate, kind: .certificate)
                    row("Provisioning Profile", file: model.credentials.profile, kind: .profile)
                    SecureField("Certificate Password (optional)", text: $model.credentials.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Wet Sign remembers your signing setup in this device’s Keychain.")
                }
                if let error = model.keychainStatus { Text(error).foregroundStyle(.red).font(.footnote) }
                if let busy = model.busy { ProgressView(busy) }
                if model.credentials.isComplete {
                    Button("Forget Credentials…", role: .destructive) { removeCredentials = true }
                }
                Section {
                    TextField("Bundle ID Prefix", text: $prefix, prompt: Text("com."))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                } header: {
                    Text("Bundle ID Prefix")
                } footer: {
                    if BundleID.normalizedPrefix(prefix) == nil {
                        Text("Use a prefix such as com. or com.example.").foregroundStyle(.red)
                    } else {
                        Text("Wet Sign adds this prefix before signing if the Bundle ID is missing it. Leave blank to disable.")
                    }
                }
                Section("Installation") {
                    Text("Install uses api.palera.in for the manifest. It receives the app name, version, Bundle ID, and a temporary local address.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(model.locked)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { if await model.saveSetup() { dismiss() } } }
                        .disabled(model.locked || !model.credentials.isComplete)
                }
            }
            .sheet(item: $selection) { kind in
                SigningFilePicker { url in
                    Task { await model.importCredential(url, isCertificate: kind == .certificate) }
                }
            }
            .confirmationDialog("Remove signing credentials?", isPresented: $removeCredentials, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { Task { await model.forgetSetup() } }
            }
        }
    }

    private func row(_ title: String, file: CredentialFile?, kind: CredentialSelection) -> some View {
        Button {
            selection = kind
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                Text(file?.name ?? (kind == .certificate ? "Choose .p12 or .pfx…" : "Choose .mobileprovision…"))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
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
