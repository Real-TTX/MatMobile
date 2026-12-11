import MatKit
import MatRemoteCore
import SwiftUI

/// What a server asks to sign in (`ScreenHost.credentials`): the user name, the password, the domain – what the request needs. "Passwort speichern"
/// only for an own connection (into the vault of this device); a login Matgate asks for goes to Matgate and nowhere else.
struct CredentialSheet: View {
    let prompt: SessionModel.CredentialPrompt
    let name: String
    let answer: (Credentials?) -> Void

    @State private var userName = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var remember = false
    @FocusState private var focus: Field?

    private enum Field { case user, password, domain }

    private var request: CredentialRequest { prompt.request }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if request.need.contains(.username) || !request.userName.isEmpty {
                        TextField("User name", text: $userName)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .user)
                            .accessibilityIdentifier("credentialUser")
                    }
                    if request.need.contains(.password) {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($focus, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(send)
                            .accessibilityIdentifier("credentialPassword")
                    }
                    if request.need.contains(.domain) || !request.domain.isEmpty {
                        TextField("Domain", text: $domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .domain)
                            .accessibilityIdentifier("credentialDomain")
                    }
                } header: {
                    Text(verbatim: name)
                } footer: {
                    if request.failed {
                        Text("The sign-in was refused. Check the user name and password.")
                            .foregroundStyle(.red)
                    } else if !prompt.canRemember {
                        Text("Matgate asks for this sign-in. It goes to Matgate and is not kept on this device.")
                    }
                }
                if prompt.canRemember && request.need.contains(.password) {
                    Section {
                        Toggle("Save password", isOn: $remember)
                            .accessibilityIdentifier("credentialRemember")
                    } footer: {
                        Text("In the keychain of this device; it never leaves it.")
                    }
                }
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { answer(nil) }
                        .accessibilityIdentifier("credentialCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign in", action: send)
                        .disabled(request.need.contains(.password) && password.isEmpty)
                        .accessibilityIdentifier("credentialSend")
                }
            }
            .matReadableWidth()
        }
        .onAppear {
            userName = request.userName
            domain = request.domain
            focus = request.need.contains(.username) && request.userName.isEmpty ? .user : .password
        }
        .tint(MatTheme.gateText)
    }

    private func send() {
        guard !(request.need.contains(.password) && password.isEmpty) else { return }
        answer(Credentials(userName: userName.trimmingCharacters(in: .whitespaces), password: password,
                           domain: domain.trimmingCharacters(in: .whitespaces), remember: prompt.canRemember && remember))
    }
}

/// A certificate this device does not know (trust on first use: "Vertrauen", "Nur diesmal", "Abbrechen"), or – a blocking red warning – another one
/// than the one trusted before at this address: someone may be in between. "Abbrechen" first.
struct CertificateSheet: View {
    let prompt: SessionModel.CertificatePrompt
    let answer: (SessionModel.CertificateAnswer) -> Void

    private var certificate: CertificateInfo { prompt.certificate }

    private var changed: Bool {
        if case .changed = prompt.kind { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Group {
                                if changed {
                                    Text("The certificate has changed")
                                } else {
                                    Text("Unknown certificate")
                                }
                            }
                            .font(.headline)
                        } icon: {
                            Image(systemName: changed ? "exclamationmark.octagon.fill" : "lock.trianglebadge.exclamationmark")
                                .foregroundStyle(changed ? .red : .orange)
                        }
                        if changed {
                            Text("This computer shows another certificate than the one you trusted. Someone could be listening in between. Only go on if you know why it changed (a new certificate, a reinstalled computer).")
                                .foregroundStyle(.red)
                        } else if certificate.systemTrusted {
                            Text("This device trusts the certificate, but you have not connected to this computer before.")
                        } else {
                            Text("This device cannot check who the computer is. Trust it if the fingerprint is the one of your computer.")
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Certificate") {
                    row("Address", KnownHosts.key(host: certificate.host, port: certificate.port))
                    if !certificate.subject.isEmpty { row("Issued to", certificate.subject) }
                    if !certificate.issuer.isEmpty { row("Issued by", certificate.issuer) }
                    row("SHA-256", KnownHosts.display(certificate.sha256), monospaced: true)
                    if case .changed(let previous) = prompt.kind {
                        row("Trusted before", KnownHosts.display(previous), monospaced: true)
                    }
                }

                Section {
                    Button(role: .cancel) {
                        answer(.cancel)
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .accessibilityIdentifier("certificateCancel")
                    if changed {
                        Button(role: .destructive) {
                            answer(.trust)
                        } label: {
                            Text("Trust the new certificate")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("certificateTrustNew")
                    } else {
                        Button {
                            answer(.trust)
                        } label: {
                            Text("Trust")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("certificateTrust")
                        Button {
                            answer(.once)
                        } label: {
                            Text("Only this time")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityIdentifier("certificateOnce")
                    }
                }
            }
            .navigationTitle(changed ? Text("Warning") : Text("Certificate"))
            .navigationBarTitleDisplayMode(.inline)
            .matReadableWidth()
        }
        .interactiveDismissDisabled(changed)
        .tint(changed ? .red : MatTheme.gateText)
    }

    private func row(_ title: LocalizedStringKey, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(monospaced ? .footnote.monospaced() : .body)
                .textSelection(.enabled)
        }
    }
}
