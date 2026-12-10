import MatKit
import SwiftUI
import UserNotifications

/// Settings (the gear): at the top the app – its logo and name, the version and the list shown (as the head of the menu of MatDo's web) –, the lists
/// (connections) and signing in, the keywords of the list shown, the reminders (at the time or before, the daily overview) and the number on the icon,
/// the name of this device, the language, about.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var adding: SignInTarget?
    @State private var reminders = Reminders.enabled
    @State private var badge = Reminders.badge
    @State private var deviceName = Connections.deviceName
    @State private var denied = false
    @State private var naming = false
    @State private var newName = ""
    @State private var minutesBefore = Reminders.minutesBefore
    @State private var digest = Reminders.digest
    @State private var digestTime = LocalDate.today().date(time: Reminders.digestTime)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MatAppHeader(logo: Image("Logo"), name: "MatDo", lines: headerLines)
                }

                Section {
                    ForEach(model.connections) { connection in
                        NavigationLink {
                            if connection.isLocal {
                                LocalListView(connection: connection)
                            } else {
                                ConnectionView(connection: connection)
                            }
                        } label: {
                            ConnectionRow(connection: connection, store: model.stores[connection.id], shown: connection.id == model.currentID && model.connections.count > 1)
                        }
                        .accessibilityIdentifier("connection")
                    }

                    Button {
                        newName = model.suggestedLocalName
                        naming = true
                    } label: {
                        Label("Add a list on this iPhone", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addLocal")
                    Button {
                        adding = .cloud(listID: nil)
                    } label: {
                        Label("Sign in with ThixCloud", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addCloud")
                    Button {
                        adding = .matdo
                    } label: {
                        Label("Connect a MatDo", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addMatDo")
                } header: {
                    Text("Lists")
                } footer: {
                    Text("A list on this iPhone needs no account; with the sync of ThixCloud it is the same as with ThixDo on your computers (one list per account). A MatDo list is the one of your server, with its teams.")
                }

                if let store = model.current {
                    Section {
                        NavigationLink {
                            KeywordsView(store: store)
                        } label: {
                            Label("Keywords", systemImage: "textformat")
                        }
                        .accessibilityIdentifier("keywords")
                    } footer: {
                        Text("Words the quick add reads, as “Projekt EIMER” – those of the list shown.")
                    }
                }

                Section {
                    Toggle("Reminders at the time of a task", isOn: $reminders)
                        .onChange(of: reminders) { _, on in
                            Reminders.enabled = on
                            if on {
                                Task {
                                    denied = !(await Reminders.requestPermission())
                                }
                            }
                            Reminders.shared.schedule()
                        }
                    if reminders {
                        Picker("Remind", selection: $minutesBefore) {
                            ForEach(Reminders.leadChoices, id: \.self) { minutes in
                                Text(minutes == 0 ? String(localized: "At the time") : minutes == 60 ? String(localized: "An hour before")
                                     : String(localized: "\(minutes) minutes before")).tag(minutes)
                            }
                        }
                        .accessibilityIdentifier("reminderLead")
                        .onChange(of: minutesBefore) { _, value in
                            Reminders.minutesBefore = value
                            Reminders.shared.schedule()
                        }
                    }

                    Toggle("Daily overview", isOn: $digest)
                        .accessibilityIdentifier("digest")
                        .onChange(of: digest) { _, on in
                            Reminders.digest = on
                            if on {
                                Task {
                                    denied = !(await Reminders.requestPermission())
                                }
                            }
                            Reminders.shared.schedule()
                        }
                    if digest {
                        DatePicker("Time of the overview", selection: $digestTime, displayedComponents: .hourAndMinute)
                            .onChange(of: digestTime) { _, value in
                                Reminders.digestTime = LocalTime.now(value)
                                Reminders.shared.schedule()
                            }
                    }

                    Toggle("Number on the app icon", isOn: $badge)
                        .onChange(of: badge) { _, on in
                            Reminders.badge = on
                            if on {
                                Task {
                                    denied = !(await Reminders.requestPermission())
                                }
                            }
                            Reminders.shared.schedule()
                        }
                    if denied {
                        Button("Allow notifications in the settings of iOS") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                openURL(url)
                            }
                        }
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("A task with a time reminds you then, with “Mark done” and “Tomorrow”; the overview says each morning what is due. The number counts what is due today and overdue.")
                }

                Section {
                    TextField("Name of this device", text: $deviceName)
                        .onSubmit { Connections.setDeviceName(deviceName.trimmingCharacters(in: .whitespaces)) }
                        .onChange(of: deviceName) { _, value in
                            let name = value.trimmingCharacters(in: .whitespaces)
                            if !name.isEmpty { Connections.setDeviceName(name) }
                        }
                } header: {
                    Text("This device")
                } footer: {
                    Text("Your other devices show it with what you changed here.")
                }

                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    } label: {
                        LabeledContent("Language", value: Self.language)
                    }
                } footer: {
                    Text("MatDo speaks German and English (for every other language of the iPhone). Change it in the settings of iOS.")
                }

                Section {
                    LabeledContent("Version", value: Self.version)
                } footer: {
                    Text(verbatim: "© Matthias Schmoldt")
                }
            }
            .navigationTitle(String(localized: "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("closeSettings")
                }
            }
            .sheet(item: $adding) { target in
                SignInView(target: target, server: nil) { adding = nil }
            }
            .alert(String(localized: "New list on this iPhone"), isPresented: $naming) {
                TextField("Name", text: $newName)
                    .accessibilityIdentifier("localName")
                Button("Add") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    model.startLocal(name: name.isEmpty ? model.suggestedLocalName : name)
                    dismiss()
                }
                .accessibilityIdentifier("addLocalConfirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its tasks stay on this iPhone; no account needed.")
            }
            .task {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                denied = settings.authorizationStatus == .denied && (reminders || badge)
            }
        }
    }

    /// Under the name: the version and the list shown.
    private var headerLines: [String] {
        var lines = [String(localized: "Version \(Self.version)")]
        if let connection = model.current?.connection {
            lines.append(connection.name + " · " + (connection.isLocal ? connection.detail : "MatDo · \(connection.detail)"))
        }

        return lines
    }

    static var language: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        let locale = Locale(identifier: code)
        return locale.localizedString(forLanguageCode: code)?.capitalized(with: locale) ?? code
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}

struct ConnectionRow: View {
    let connection: Connection
    let store: ListStore?
    var shown = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connection.symbol)
                .foregroundStyle(MatTheme.doRedText)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.name)
                Text(connection.isLocal ? connection.detail : "MatDo · \(connection.detail)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if store?.state == .signedOut {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .accessibilityLabel(String(localized: "Signed out"))
            } else if shown {
                Text("Shown")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One list: its name, the account, where the sync stands, signing in again, removing it from the iPhone.
struct ConnectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let connection: Connection
    @State private var name = ""
    @State private var signingIn = false
    @State private var confirmRemove = false

    var body: some View {
        let store = model.stores[connection.id]
        Form {
            Section {
                TextField("Name", text: $name)
                    .onSubmit { save() }
                LabeledContent("Server", value: connection.detail)
                if let account = store?.me?.name ?? connection.accountName, !account.isEmpty {
                    LabeledContent("Account", value: account)
                }
            }

            if let store {
                Section {
                    LabeledContent("Last sync", value: store.lastSync.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Never"))
                    LabeledContent("Changes waiting", value: "\(store.pending)")
                    LabeledContent("Tasks", value: "\(store.index.open.count)")
                    SyncBanner(store: store)
                    Button("Sync now") {
                        Task { await store.sync() }
                    }
                    .disabled(store.isSyncing)
                } header: {
                    Text("Sync")
                }
            }

            Section {
                Button("Sign in again") { signingIn = true }
                if model.currentID != connection.id {
                    Button("Show this list") {
                        model.show(connection.id)
                    }
                }
            } footer: {
                Text("This iPhone is under Settings › Connected apps in MatDo; “Disconnect” there signs it out.")
            }

            Section {
                Button("Remove from this iPhone", role: .destructive) {
                    confirmRemove = true
                }
            } footer: {
                Text("The tasks stay on the server; the iPhone forgets the list and its changes that did not go up yet.")
            }
        }
        .navigationTitle(connection.name)
        .onAppear { name = connection.name }
        .onDisappear { save() }
        .sheet(isPresented: $signingIn) {
            SignInView(target: .matdo, server: connection.serverURL) { signingIn = false }
        }
        .confirmationDialog(String(localized: "Remove “\(connection.name)” from this iPhone?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                model.remove(connection)
                dismiss()
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, trimmed != connection.name, model.connections.contains(where: { $0.id == connection.id }) {
            model.rename(connection, to: trimmed)
        }
    }
}

/// A list on this iPhone: its name, what it holds, the sync with ThixCloud (switched on by a sign-in in the browser, off keeps the list here), deleting it.
struct LocalListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let connection: Connection
    @State private var name = ""
    @State private var confirmDelete = false
    @State private var confirmUnlink = false
    @State private var signingIn: SignInTarget?
    @State private var unlinking = false

    var body: some View {
        // the connection as it is now (the sync may have been switched since the page opened)
        let current = model.connections.first { $0.id == connection.id } ?? connection
        let store = model.stores[connection.id]
        let open = store?.index.open.count ?? 0
        Form {
            Section {
                TextField("Name", text: $name)
                    .onSubmit { save() }
                    .accessibilityIdentifier("listName")
                LabeledContent("Tasks", value: "\(open)")
                LabeledContent("Projects", value: "\(max((store?.index.projects.count ?? 1) - 1, 0))")
                if model.currentID != connection.id {
                    Button("Show this list") {
                        model.show(connection.id)
                    }
                }
            } footer: {
                Text("The list is kept on this iPhone (and in its backup) – with the sync also in ThixCloud.")
            }

            Section {
                Toggle(isOn: Binding(get: { current.syncsWithCloud || signingIn != nil }, set: { on in
                    if on {
                        signingIn = .cloud(listID: connection.id)
                    } else {
                        confirmUnlink = true
                    }
                })) {
                    Label("Sync with ThixCloud", systemImage: "icloud")
                }
                .disabled(unlinking)
                .accessibilityIdentifier("cloudSync")

                if current.syncsWithCloud, let store {
                    if let account = current.accountName, !account.isEmpty {
                        LabeledContent("Account", value: account)
                    }

                    if current.server != Connection.defaultCloud {
                        LabeledContent("Cloud", value: current.serverURL.map(MatServer.display) ?? current.server)
                    }

                    LabeledContent("Last sync", value: store.lastSync.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Never"))
                    LabeledContent("Changes waiting", value: "\(store.pending)")
                    SyncBanner(store: store)
                    Button("Sync now") {
                        Task { await store.sync() }
                    }
                    .disabled(store.isSyncing)
                    if store.state == .signedOut {
                        Button("Sign in again") { signingIn = .cloud(listID: connection.id) }
                    }
                }
            } header: {
                Text("ThixCloud")
            } footer: {
                Text(current.syncsWithCloud
                     ? String(localized: "The list is the cloud list of this account – the same as with ThixDo on your computers. Switched off, it stays on this iPhone as it is.")
                     : String(localized: "Sign in to ThixCloud in the browser: the tasks of this list go up, those of your account come down. An account has one cloud list."))
            }

            Section {
                Button("Delete list", role: .destructive) {
                    confirmDelete = true
                }
                .accessibilityIdentifier("deleteList")
            } footer: {
                Text(current.syncsWithCloud ? String(localized: "Deletes the list from this iPhone; in ThixCloud it stays.")
                                            : String(localized: "Deletes the list and its tasks from this iPhone. This cannot be undone."))
            }
        }
        .navigationTitle(current.name)
        .onAppear { name = connection.name }
        .onDisappear { save() }
        .sheet(item: $signingIn) { target in
            SignInView(target: target, server: current.serverURL) { signingIn = nil }
        }
        .confirmationDialog(String(localized: "Delete “\(current.name)” and its tasks?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete list", role: .destructive) {
                model.remove(current)
                dismiss()
            }
        } message: {
            if current.syncsWithCloud {
                Text("In ThixCloud the list stays.")
            } else {
                Text("\(open) tasks") + Text(verbatim: " · ") + Text("This cannot be undone.")
            }
        }
        .confirmationDialog(String(localized: "Stop syncing with ThixCloud?"), isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Stop syncing", role: .destructive) {
                unlinking = true
                Task {
                    await model.unlinkCloud(current)
                    unlinking = false
                }
            }
        } message: {
            Text("The list stays on this iPhone as it is; this iPhone is signed out of the cloud. The cloud list stays in ThixCloud.")
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let current = model.connections.first(where: { $0.id == connection.id }), trimmed != current.name {
            model.rename(current, to: trimmed)
        }
    }
}
