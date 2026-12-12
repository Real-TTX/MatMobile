import MatKit
import MatSSH
import SwiftUI
import UniformTypeIdentifiers

/// A connection of this device, new or changed: what it IS (ThixGate's fields) and, only when asked for, its password in the keychain.
struct ConnectionForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let original: RemoteConnection?

    @State private var draft: RemoteConnection
    @State private var portText: String
    @State private var password = ""
    @State private var keepPassword = false
    /// The person set "Im Schlüsselbund speichern" by hand: typing a password no longer switches it on.
    @State private var keepPasswordChosen = false
    @State private var hasStoredPassword = false
    @State private var problem: LibraryError?
    @State private var saving = false
    /// The SSH key: what saving does with it, whether the keychain has one, and the importer.
    @State private var keyChange = KeyChange.keep
    @State private var hasStoredKey = false
    @State private var importingKey = false
    @State private var keyProblem: String?

    /// The resolutions offered (ThixGate's "auto", "native" or "WxH").
    static let resolutions = ["auto", "native", "1280x800", "1366x768", "1600x900", "1920x1080", "2560x1440"]

    init(original: RemoteConnection?, folderID: UUID?) {
        self.original = original
        var draft = original ?? RemoteConnection()
        if original == nil {
            draft.folderId = folderID
            // a connection made here checks the certificate (trust on first use); ThixGate's own default is to ignore it
            draft.ignoreCertificate = false
        }
        _draft = State(initialValue: draft)
        _portText = State(initialValue: draft.port > 0 ? String(draft.port) : "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                        .accessibilityIdentifier("connectionName")
                    if draft.protocolKind.isSupported {
                        Picker("Protocol", selection: $draft.protocolKind) {
                            Text(verbatim: "RDP").tag(RemoteProtocol.rdp)
                            Text(verbatim: "VNC").tag(RemoteProtocol.vnc)
                            Text(verbatim: "SSH").tag(RemoteProtocol.ssh)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("connectionProtocol")
                    } else {
                        LabeledContent("Protocol") {
                            Text(verbatim: draft.protocolKind.label)
                        }
                    }
                    TextField("Address (computer name or IP)", text: $draft.host)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connectionHost")
                    TextField("Port", text: $portText)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("connectionPort")
                } footer: {
                    if !draft.protocolKind.isSupported {
                        Text("MatGate cannot open this protocol yet; the connection is kept as it is.")
                    } else {
                        Text("Port empty: \(String(draft.protocolKind.defaultPort)).")
                    }
                }

                Section {
                    TextField("User", text: $draft.userName)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connectionUser")
                    if draft.protocolKind == .rdp {
                        TextField("Domain", text: $draft.domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    SecureField(text: $password, prompt: hasStoredPassword ? Text("Saved") : Text("Password")) {
                        Text("Password")
                    }
                    .textContentType(.password)
                    .accessibilityIdentifier("connectionPassword")
                    // A password typed here is meant to be used (user 11.12.2026: "obwohl man Password eingibt, muss man das nochmal eingeben"):
                    // typing one switches the keychain on, unless the person set the switch by hand – off, it is asked for at every connection.
                    .onChange(of: password) { _, typed in
                        if !typed.isEmpty && !keepPasswordChosen { keepPassword = true }
                    }
                    Toggle("Save in the keychain", isOn: Binding(get: { keepPassword }, set: { keepPassword = $0; keepPasswordChosen = true }))
                        .accessibilityIdentifier("keepPassword")
                } header: {
                    Text("Sign-in")
                } footer: {
                    Text("A password typed here is saved in this device's keychain and never leaves it. Switched off, MatGate asks for it at every connection.")
                }

                if draft.protocolKind == .ssh {
                    keySection
                }

                Section {
                    Picker("Folder", selection: $draft.folderId) {
                        Text("No folder").tag(UUID?.none)
                        ForEach(folderChoices, id: \.id) { choice in
                            Text(verbatim: choice.title).tag(Optional(choice.id))
                        }
                    }
                }

                if draft.protocolKind.isSupported && !draft.protocolKind.isTerminal {
                    Section {
                        Picker("Quality", selection: $draft.quality) {
                            ForEach(SessionQuality.allCases, id: \.self) { quality in
                                qualityName(quality).tag(quality)
                            }
                        }
                        Picker("Resolution", selection: $draft.resolution) {
                            ForEach(resolutionChoices, id: \.self) { resolution in
                                resolutionName(resolution).tag(resolution)
                            }
                        }
                        if draft.protocolKind == .rdp {
                            Picker("Keyboard layout", selection: $draft.keyboardLayout) {
                                ForEach(layoutChoices, id: \.self) { id in
                                    Text(verbatim: KeyboardLayoutId.displayName(id)).tag(id)
                                }
                            }
                            Toggle("Do not check the certificate", isOn: $draft.ignoreCertificate)
                        }
                    } header: {
                        Text("Session")
                    } footer: {
                        if draft.protocolKind == .vnc {
                            Text("VNC without encryption: only in your own network or through a VPN.")
                        } else if draft.ignoreCertificate {
                            Text("Without the check MatGate does not notice when another computer answers at this address.")
                        } else {
                            Text("The first time MatGate shows the certificate and asks; a changed certificate is a warning.")
                        }
                    }
                }

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                    Toggle("Favorite", isOn: $draft.isFavorite)
                }

                if draft.via == .matgate {
                    Section {
                        Label("In ThixGate this connection goes through Matgate.", systemImage: "arrow.triangle.branch")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let problem {
                    Section {
                        Label(problem.message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("formProblem")
                    }
                }
            }
            .matReadableWidth()
            .navigationTitle(original == nil ? Text("New connection") : Text("Edit connection"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("cancelConnection")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(saving)
                        .accessibilityIdentifier("saveConnection")
                }
            }
            .onAppear {
                if let original {
                    hasStoredPassword = model.vault.hasPassword(original.id)
                    keepPassword = hasStoredPassword
                    hasStoredKey = model.vault.privateKey(for: original.id) != nil
                }
            }
            .fileImporter(isPresented: $importingKey, allowedContentTypes: [.data, .text, .item]) { result in
                if case .success(let url) = result { importKey(url) }
            }
        }
    }

    // MARK: - the SSH key

    /// Whether the connection has a key now (in the keychain, or chosen in this form).
    private var hasKey: Bool {
        switch keyChange {
        case .set: return true
        case .remove: return false
        case .keep: return hasStoredKey
        }
    }

    private var keySection: some View {
        Section {
            if hasKey {
                LabeledContent("Key") {
                    Text(verbatim: draft.keyFile.isEmpty ? String(localized: "Imported") : draft.keyFile)
                        .accessibilityIdentifier("connectionKeyName")
                }
                Button("Remove key", role: .destructive) {
                    keyChange = .remove
                    draft.keyFile = ""
                    keyProblem = nil
                }
                .accessibilityIdentifier("removeKey")
            } else if !draft.keyFile.isEmpty {
                // ThixGate's path of a key on a desktop: the file is not on this device
                LabeledContent("Key") {
                    Text(verbatim: (draft.keyFile as NSString).lastPathComponent)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                importingKey = true
            } label: {
                Label(hasKey ? "Import another key file" : "Import key file", systemImage: "doc.badge.plus")
            }
            .accessibilityIdentifier("importKey")
            PasteButton(payloadType: String.self) { texts in
                let text = texts.joined(separator: "\n")
                Task { @MainActor in takeKey(text, name: "") }
            }
            .accessibilityIdentifier("pasteKey")
            if let keyProblem {
                Label(keyProblem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.footnote)
                    .accessibilityIdentifier("keyProblem")
            }
        } header: {
            Text("Key")
        } footer: {
            if !hasKey && !draft.keyFile.isEmpty {
                Text("ThixGate's key file is not on this device. Import it here (Ed25519 or ECDSA); until then MatGate signs in with the password.")
            } else {
                Text("A private key (Ed25519 or ECDSA, OpenSSH or PEM; with a passphrase too) stays in the keychain of this device. The first time MatGate shows the server's host key and asks; a changed host key is a warning.")
            }
        }
    }

    private func importKey(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count < 64 * 1024, let text = String(data: data, encoding: .utf8) else {
            keyProblem = String(localized: "The file is no private key.")
            return
        }
        takeKey(text, name: url.lastPathComponent)
    }

    /// A key from a file or the clipboard: checked (a public key, an RSA key, rubbish are said), kept when saving.
    private func takeKey(_ text: String, name: String) {
        guard SSHPrivateKey.looksLikeKey(text) else {
            keyProblem = text.hasPrefix("ssh-") ? String(localized: "This is a public key. MatGate needs the private key (the file without .pub).")
                : String(localized: "The file is no private key.")
            return
        }
        keyProblem = nil
        if !SSHPrivateKey.isEncrypted(text) {
            do {
                _ = try SSHPrivateKey(text: text)
            } catch SSHPrivateKey.ParseError.unsupportedType(let type) {
                keyProblem = String(localized: "\(type) keys are not supported yet; use an Ed25519 or ECDSA key. MatGate signs in with the password meanwhile.")
            } catch {
                keyProblem = String(localized: "The key cannot be read.")
                return
            }
        }
        keyChange = .set(text)
        draft.keyFile = name.isEmpty ? (draft.keyFile.isEmpty ? "id_key" : (draft.keyFile as NSString).lastPathComponent) : name
    }

    private struct FolderChoice {
        let id: UUID
        let title: String
    }

    /// Every folder of the library, indented under its parent.
    private var folderChoices: [FolderChoice] {
        func walk(_ folders: [TreeFolder], depth: Int) -> [FolderChoice] {
            folders.flatMap { [FolderChoice(id: $0.id, title: String(repeating: "   ", count: depth) + $0.name)] + walk($0.folders, depth: depth + 1) }
        }
        return walk(LibraryTree(library: model.data, accounts: [], matgate: [:]).own.folders, depth: 0)
    }

    private var resolutionChoices: [String] {
        Self.resolutions.contains(draft.resolution) ? Self.resolutions : Self.resolutions + [draft.resolution]
    }

    private var layoutChoices: [UInt32] {
        let ids = KeyboardLayoutId.all.map(\.id)
        return ids.contains(draft.keyboardLayout) ? ids : ids + [draft.keyboardLayout]
    }

    private func qualityName(_ quality: SessionQuality) -> Text {
        switch quality {
        case .auto: return Text("Automatic")
        case .medium: return Text("Medium")
        case .low: return Text("Low (slow networks)")
        case .fast: return Text("Fast (16 bits)")
        }
    }

    private func resolutionName(_ resolution: String) -> Text {
        switch resolution {
        case "auto": return Text("Fit to window")
        case "native": return Text("The computer's")
        default: return Text(verbatim: resolution.replacingOccurrences(of: "x", with: " × "))
        }
    }

    private func save() {
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            draft.port = 0
        } else if let port = Int(trimmed) {
            draft.port = port
        } else {
            problem = LibraryError(message: String(localized: "The port must be between 1 and 65535 (empty: the default)."), field: "Port")
            return
        }

        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.save(draft, password: password, keepPassword: keepPassword,
                                     key: draft.protocolKind == .ssh ? keyChange : (hasStoredKey ? .remove : .keep))
                dismiss()
            } catch let error as LibraryError {
                problem = error
            } catch {
                problem = LibraryError(message: error.localizedDescription)
            }
        }
    }
}
