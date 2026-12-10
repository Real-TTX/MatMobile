import MatKit
import SafariServices
import SwiftUI

/// The first start: where the tasks live – on this iPhone (one tap, no account), in ThixCloud or on a MatDo server.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var kind: Connection.Kind?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "checklist")
                            .font(.system(size: 52, weight: .light))
                            .foregroundStyle(MatTheme.doRedText)
                        Text(verbatim: "MatDo")
                            .font(.largeTitle.bold())
                        Text("Your tasks – on this iPhone, in ThixCloud or on your own MatDo.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)

                Section {
                    Button {
                        model.startLocal(name: model.suggestedLocalName)
                    } label: {
                        Label("Start on this iPhone", systemImage: "iphone")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .listRowBackground(MatTheme.doRed)
                    .accessibilityIdentifier("startLocal")
                } footer: {
                    Text("No account: your tasks stay on this iPhone. Later you can connect ThixCloud or a MatDo – and move the list into ThixCloud.")
                }

                Section {
                    Button {
                        kind = .matcloud
                    } label: {
                        Label("ThixCloud", systemImage: "icloud")
                    }
                    .accessibilityIdentifier("chooseCloud")
                } footer: {
                    Text("The cloud of the Thix apps: your tasks on the iPhone and with ThixDo on your computers.")
                }

                Section {
                    Button {
                        kind = .matdo
                    } label: {
                        Label("MatDo server", systemImage: "server.rack")
                    }
                    .accessibilityIdentifier("chooseMatDo")
                } footer: {
                    Text("Your own MatDo – with teams, its quick add and its keywords.")
                }
            }
            .sheet(item: Binding(get: { kind.map(KindBox.init) }, set: { kind = $0?.kind })) { box in
                SignInView(kind: box.kind, server: nil) { kind = nil }
            }
        }
    }
}

private struct KindBox: Identifiable {
    let kind: Connection.Kind
    var id: String { kind.rawValue }
}

/// Connecting a list: the address (the cloud filled in), then the code the person confirms in the browser (signed in there as always, also through
/// MatIdentity) – the app never sees a password. ThixCloud: MatCloud's sign-in in the browser for app `do`; MatDo: its `device/start` + `device/poll`.
struct SignInView: View {
    @Environment(AppModel.self) private var model
    let kind: Connection.Kind
    let server: URL?
    let onDone: () -> Void

    @State private var address = ""
    @State private var code: String?
    @State private var page: URL?
    @State private var connecting: URL?
    @State private var busy = false
    @State private var error: String?
    @State private var showPage = false
    @State private var waiting: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                if let code {
                    codeSection(code)
                } else {
                    Section {
                        TextField(kind == .matcloud ? "cloud.thixapps.de" : "do.example.com", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit(connect)
                            .accessibilityIdentifier("server")
                        Button(action: connect) {
                            HStack {
                                Text("Connect")
                                Spacer()
                                if busy { ProgressView() }
                            }
                        }
                        .disabled(busy || MatServer.normalize(address) == nil)
                        .accessibilityIdentifier("connect")
                    } header: {
                        Text(kind == .matcloud ? String(localized: "Address of the cloud") : String(localized: "Address of your MatDo"))
                    } footer: {
                        Text(kind == .matcloud ? String(localized: "You allow this iPhone in the cloud in the browser. The app never sees your password.")
                                               : String(localized: "You allow this iPhone in MatDo in the browser. The app never sees your password."))
                    }
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(kind == .matcloud ? String(localized: "ThixCloud") : String(localized: "MatDo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        waiting?.cancel()
                        onDone()
                    }
                }
            }
            .onAppear {
                if let server {
                    address = MatServer.display(server)
                } else if kind == .matcloud && address.isEmpty {
                    address = MatServer.display(URL(string: Connection.defaultCloud)!)
                }
            }
            .sheet(isPresented: $showPage) {
                if let page {
                    SafariView(url: page).ignoresSafeArea()
                }
            }
        }
    }

    private func codeSection(_ code: String) -> some View {
        Section {
            VStack(spacing: 10) {
                Text("Your code")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(code)
                    .font(.system(size: 36, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("userCode")
                Text(kind == .matcloud ? String(localized: "Sign in to the cloud, check that it shows this code and allow the iPhone. The app goes on by itself.")
                                       : String(localized: "Open MatDo, check that it shows this code and allow the iPhone. The app goes on by itself."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ProgressView()
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            Button {
                showPage = true
            } label: {
                Label(kind == .matcloud ? String(localized: "Open the cloud") : String(localized: "Open MatDo"), systemImage: "safari")
            }
            .accessibilityIdentifier("openPage")

            Button("Cancel", role: .cancel) {
                waiting?.cancel()
                self.code = nil
            }
        } header: {
            Text(connecting.map(MatServer.display) ?? "")
        }
    }

    private func connect() {
        guard let server = MatServer.normalize(address), !busy else { return }
        busy = true
        error = nil
        waiting?.cancel()
        let deviceName = String(localized: "MatDo on \(UIDevice.current.model)")
        waiting = Task {
            defer { busy = false }
            do {
                if kind == .matcloud {
                    let client = MatCloudClient(server: server, token: nil, userAgent: ListStore.userAgent, session: session(server))
                    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
                    let start = try await client.startLink(app: Connection.cloudApp, deviceName: deviceName, appVersion: version)
                    begin(server, code: start.code, page: start.verificationUrl)
                    let login = try await client.waitForLink(start)
                    finish(server, token: login.token, account: login.account.displayName.isEmpty ? login.account.userName : login.account.displayName)
                } else {
                    let client = MatClient(baseURL: MatDoAPI.apiBase(server), token: nil, session: session(server))
                    let start = try await DeviceSignIn.start(client, app: Connection.matdoClient, deviceName: deviceName)
                    begin(server, code: start.userCode, page: start.verificationUrl)
                    let token = try await DeviceSignIn.waitForToken(client, start: start)
                    finish(server, token: token.token, account: token.accountName ?? "")
                }
            } catch is CancellationError {
                return
            } catch DeviceSignInError.expired, CloudSignInError.expired {
                reset(String(localized: "The code expired. Please connect again."))
            } catch CloudSignInError.denied {
                reset(String(localized: "The sign-in was refused in the browser."))
            } catch let failure as MatAPIError where failure.status == 404 {
                reset(kind == .matcloud ? String(localized: "There is no cloud at this address.")
                                        : String(localized: "There is no MatDo at this address (or it is too old for the app)."))
            } catch let failure as MatAPIError where kind == .matcloud && failure.field == "app" {
                reset(String(localized: "This cloud does not know MatDo yet."))
            } catch {
                reset(error.localizedDescription)
            }
        }
    }

    private func session(_ server: URL) -> URLSession {
        #if DEBUG
        if server.host() == DemoCloud.server.host() {
            return DemoCloud.shared.session
        }
        #endif
        return .shared
    }

    private func begin(_ server: URL, code: String, page: String) {
        address = MatServer.display(server)
        connecting = server
        self.code = code
        self.page = URL(string: page)
        busy = false
        #if DEBUG
        if server.host() == DemoCloud.server.host() { return }
        #endif
        showPage = self.page != nil
    }

    private func finish(_ server: URL, token: String, account: String) {
        showPage = false
        model.connected(kind: kind, server: server, token: token, accountName: account)
        onDone()
    }

    private func reset(_ message: String) {
        showPage = false
        code = nil
        error = message
    }
}

/// The page of the cloud or of MatDo inside the app: the app stays in front and goes on by itself once the device is allowed.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(MatTheme.doRedText)
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
