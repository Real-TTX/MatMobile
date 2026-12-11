import MatKit
import SwiftUI

/// What the sidebar of a wide screen chose.
enum SidebarItem: Hashable {
    case session(String)
    case scope(LibraryScope)
}

/// MatGate on a wide screen (an iPad, its app in a large window): the sidebar – Offene Sitzungen, Favoriten, Auf diesem Gerät with its folders, one
/// section per Matgate – beside a level of the library or a session (docs/MATGATE.md › 8).
struct LibrarySplitView: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryEditor.self) private var editor
    @State private var selection: SidebarItem? = .scope(.own(folder: nil))
    @State private var settings = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack {
                detail
                    .navigationDestination(for: LibraryScope.self) { ScopeView(scope: $0) }
            }
            .id(selection)
        }
        .onChange(of: model.sessions.presented) { _, id in
            if let id {
                selection = .session(id)
            }
        }
        // `presented` follows the sidebar: leaving a session for a folder clears it, so opening that connection again changes it and shows the
        // session (else the second `open` of a running session left the folder on screen)
        .onChange(of: selection) { _, item in
            if case .session(let id) = item {
                model.sessions.presented = id
            } else {
                model.sessions.presented = nil
            }
        }
        .onChange(of: model.sessions.sessions) { _, sessions in
            if case .session(let id) = selection, !sessions.contains(where: { $0.id == id }) {
                selection = .scope(.own(folder: nil))
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { settings = false }
                        }
                    }
            }
            .environment(model)
            .environment(editor)
        }
    }

    private var sidebar: some View {
        let tree = model.tree
        return List(selection: $selection) {
            if !model.sessions.sessions.isEmpty {
                Section("Open sessions") {
                    ForEach(model.sessions.sessions) { session in
                        Label {
                            Text(verbatim: session.target.name)
                        } icon: {
                            Image(systemName: session.target.protocolKind.symbol)
                        }
                        .tag(SidebarItem.session(session.id))
                        .accessibilityIdentifier("sidebar.session")
                    }
                }
            }

            if !tree.favorites.isEmpty {
                Section("Favorites") {
                    ForEach(tree.favorites) { entry in
                        Button {
                            model.open(entry)
                        } label: {
                            Label {
                                Text(verbatim: entry.name)
                            } icon: {
                                Image(systemName: "star.fill")
                                    .foregroundStyle(.yellow)
                            }
                        }
                        .accessibilityIdentifier("sidebar.favorite")
                    }
                }
            }

            Section("On this device") {
                Label("All connections", systemImage: "desktopcomputer")
                    .badge(tree.own.count)
                    .tag(SidebarItem.scope(.own(folder: nil)))
                    .accessibilityIdentifier("sidebar.own")
                OutlineGroup(tree.own.folders, children: \.children) { folder in
                    folderLabel(folder)
                }
            }

            ForEach(tree.sections.dropFirst()) { section in
                Section {
                    Label("All connections", systemImage: "server.rack")
                        .badge(section.count)
                        .tag(SidebarItem.scope(section.scope))
                        .accessibilityIdentifier("sidebar.matgate")
                    OutlineGroup(section.folders, children: \.children) { folder in
                        folderLabel(folder)
                    }
                } header: {
                    Text(verbatim: section.title)
                }
            }
        }
        .navigationTitle(Text(verbatim: "MatGate"))
        .refreshable { await model.refreshAll(force: true) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    settings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("sidebar.settings")
            }
        }
    }

    private func folderLabel(_ folder: TreeFolder) -> some View {
        Label(title: { Text(verbatim: folder.name) }, icon: { Image(systemName: "folder") })
            .badge(folder.count)
            .tag(SidebarItem.scope(folder.scope))
            .accessibilityIdentifier("sidebar.folder")
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .session(let id):
            if let session = model.sessions.session(id) {
                SessionView(session: session, manager: model.sessions)
                    .navigationTitle(Text(verbatim: session.target.name))
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                ContentUnavailableView("The session has ended", systemImage: "rectangle.slash")
            }
        case .scope(let scope):
            ScopeView(scope: scope)
        case nil:
            ContentUnavailableView("Choose a connection", systemImage: "desktopcomputer")
        }
    }
}
