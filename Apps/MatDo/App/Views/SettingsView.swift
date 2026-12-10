import MatKit
import SwiftUI
import UserNotifications

/// Settings (the gear): the lists (connections) and signing in, the reminders and the number on the icon, the name of this device, the language, about.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var adding: Connection.Kind?
    @State private var reminders = Reminders.enabled
    @State private var badge = Reminders.badge
    @State private var deviceName = Connections.deviceName
    @State private var denied = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            Form {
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
                        adding = .matcloud
                    } label: {
                        Label("Add a ThixCloud list", systemImage: "plus")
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
                    Text("A list on this iPhone needs no account and stays here; a ThixCloud list is the same on the iPhone and with ThixDo on your computers; a MatDo list is the one of your server, with its teams.")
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
                    Text("A task with a time reminds you then, with “Mark done” and “Tomorrow”. The number counts what is due today and overdue.")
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
            .sheet(item: Binding(get: { adding.map(AddKind.init) }, set: { adding = $0?.kind })) { item in
                SignInView(kind: item.kind, server: nil) { adding = nil }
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

private struct AddKind: Identifiable {
    let kind: Connection.Kind
    var id: String { kind.rawValue }
}

struct ConnectionRow: View {
    let connection: Connection
    let store: ListStore?
    var shown = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: connection.kind.symbol)
                .foregroundStyle(MatTheme.doRedText)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.name)
                Text(connection.kind == .matcloud ? "ThixCloud · \(connection.detail)" : connection.isLocal ? connection.detail : "MatDo · \(connection.detail)")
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
                LabeledContent(connection.kind == .matcloud ? String(localized: "Cloud") : String(localized: "Server"), value: connection.detail)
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
                Text(connection.kind == .matcloud ? String(localized: "This iPhone is one of the devices of your cloud account; remove it there to sign it out everywhere.")
                                                  : String(localized: "This iPhone is under Settings › Connected apps in MatDo; “Disconnect” there signs it out."))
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
            SignInView(kind: connection.kind, server: connection.serverURL) { signingIn = false }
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

/// A list on this iPhone: its name, what it holds, moving it into a ThixCloud list, deleting it (its tasks with it).
struct LocalListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let connection: Connection
    @State private var name = ""
    @State private var confirmDelete = false
    @State private var moveTarget: Connection?
    @State private var confirmMove = false
    @State private var moving = false
    @State private var failure: String?

    var body: some View {
        let store = model.stores[connection.id]
        let open = store?.index.open.count ?? 0
        let clouds = model.connections.filter { $0.kind == .matcloud }
        Form {
            Section {
                TextField("Name", text: $name)
                    .onSubmit { save() }
                    .accessibilityIdentifier("listName")
                LabeledContent("Stored", value: String(localized: "On this iPhone"))
                LabeledContent("Tasks", value: "\(open)")
                LabeledContent("Projects", value: "\(max((store?.index.projects.count ?? 1) - 1, 0))")
                if model.currentID != connection.id {
                    Button("Show this list") {
                        model.show(connection.id)
                    }
                }
            } footer: {
                Text("This list has no account and is not synced: its tasks are only on this iPhone (and in its backup).")
            }

            Section {
                if clouds.isEmpty {
                    Text("Add a ThixCloud list first (Settings › Lists); then this list can move into it.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(clouds) { cloud in
                        Button {
                            moveTarget = cloud
                            confirmMove = true
                        } label: {
                            HStack {
                                Label(String(localized: "Move into “\(cloud.name)”"), systemImage: "icloud.and.arrow.up")
                                Spacer()
                                if moving && moveTarget?.id == cloud.id { ProgressView() }
                            }
                        }
                        .disabled(moving)
                    }
                }
            } header: {
                Text("ThixCloud")
            } footer: {
                Text("Moves every task, project and label into the ThixCloud list (projects and labels of the same name are joined); then this list is deleted from the iPhone.")
            }

            Section {
                Button("Delete list", role: .destructive) {
                    confirmDelete = true
                }
                .accessibilityIdentifier("deleteList")
            } footer: {
                Text("Deletes the list and its tasks from this iPhone. This cannot be undone.")
            }
        }
        .navigationTitle(connection.name)
        .onAppear { name = connection.name }
        .onDisappear { save() }
        .confirmationDialog(String(localized: "Delete “\(connection.name)” and its tasks?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete list", role: .destructive) {
                model.remove(connection)
                dismiss()
            }
        } message: {
            Text("\(open) tasks") + Text(verbatim: " · ") + Text("This cannot be undone.")
        }
        .confirmationDialog(String(localized: "Move into “\(moveTarget?.name ?? "")”?"),
                            isPresented: $confirmMove,
                            titleVisibility: .visible) {
            Button("Move") {
                guard let target = moveTarget else { return }
                move(into: target)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(open) tasks") + Text(verbatim: " · ") + Text("They go into ThixCloud; this list is deleted from the iPhone afterwards.")
        }
        .alert(String(localized: "Not moved"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func move(into target: Connection) {
        moving = true
        Task {
            defer {
                moving = false
                moveTarget = nil
            }
            do {
                try await model.move(connection, into: target)
                dismiss()
            } catch {
                failure = String(localized: "ThixCloud could not be reached. Nothing was changed – please try again with a network.")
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
