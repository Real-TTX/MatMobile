import MatKit
import SwiftUI

/// Projekte: the projects (the inbox first, favourites marked), the labels, the filters and Erledigt.
struct ProjectsView: View {
    let store: ListStore
    @State private var newProject = false
    @State private var newLabel = false

    var body: some View {
        List {
            if store.state != .ok && store.state != .idle {
                SyncBanner(store: store)
            }

            Section {
                ForEach(store.index.projects) { project in
                    NavigationLink {
                        ProjectTasksView(store: store, projectID: project.id)
                    } label: {
                        ProjectRow(project: project, count: count(project.id))
                    }
                    .accessibilityIdentifier("project")
                }

                Button {
                    newProject = true
                } label: {
                    Label("Add project", systemImage: "plus")
                }
                .accessibilityIdentifier("addProject")
            } header: {
                Text("Projects")
            }

            Section {
                ForEach(store.index.labels) { label in
                    NavigationLink {
                        LabelTasksView(store: store, labelID: label.id)
                    } label: {
                        HStack {
                            Image(systemName: "tag.fill")
                                .foregroundStyle(Color(hexText: label.color))
                            Text(label.name)
                            Spacer()
                            Text("\(store.index.open.filter { $0.labels.contains(label.id) }.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            store.deleteLabel(label.id)
                        } label: {
                            Label("Delete label", systemImage: "trash")
                        }
                    }
                }

                Button {
                    newLabel = true
                } label: {
                    Label("Add label", systemImage: "plus")
                }
            } header: {
                Text("Labels")
            }

            Section {
                ForEach(TaskFilter.presets) { filter in
                    NavigationLink {
                        FilterResultView(store: store, filter: filter)
                    } label: {
                        Label(filter.title, systemImage: filter.icon)
                    }
                }

                NavigationLink {
                    CompletedView(store: store)
                } label: {
                    Label("Completed", systemImage: "checkmark.circle")
                }
                .accessibilityIdentifier("completed")
            } header: {
                Text("Filters")
            }
        }
        .navigationTitle(String(localized: "Projects"))
        .refreshable { await store.sync() }
        .sheet(isPresented: $newProject) {
            ProjectEditor(store: store, project: nil)
        }
        .sheet(isPresented: $newLabel) {
            LabelEditor(store: store)
        }
    }

    private func count(_ projectID: String) -> Int {
        store.index.open.filter { $0.projectId == projectID }.count
    }
}

struct ProjectRow: View {
    let project: DoProject
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: project.isInbox ? "tray.fill" : project.teamId != nil ? "person.2.fill" : "circle.fill")
                .font(project.isInbox || project.teamId != nil ? .body : .caption)
                .foregroundStyle(project.isInbox ? MatTheme.doRedText : Color(hexText: project.color))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.isInbox ? String(localized: "Inbox") : project.name)
                if let team = project.teamName {
                    Text(team)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if project.isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            }

            Spacer()
            if count > 0 {
                Text("\(count)")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A new project or the one edited: name, colour of MatDo's palette, favourite.
struct ProjectEditor: View {
    let store: ListStore
    let project: DoProject?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "#246fe0"
    @State private var favorite = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                    .accessibilityIdentifier("projectName")
                ColorChoice(color: $color)
                Toggle("Favourite", isOn: $favorite)
            }
            .navigationTitle(project == nil ? String(localized: "New project") : String(localized: "Edit project"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        if let project {
                            store.updateProject(project.id, ["name": .string(trimmed), "color": .string(color), "isFavorite": .bool(favorite)])
                        } else {
                            let id = store.addProject(name: trimmed, color: color)
                            if favorite {
                                store.updateProject(id, ["isFavorite": true])
                            }
                        }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("saveProject")
                }
            }
            .onAppear {
                if let project {
                    name = project.name
                    color = project.color
                    favorite = project.isFavorite
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct LabelEditor: View {
    let store: ListStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "#808080"

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                ColorChoice(color: $color)
            }
            .navigationTitle(String(localized: "New label"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.addLabel(name: name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-"), color: color)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The colours of MatDo's palette as dots.
struct ColorChoice: View {
    @Binding var color: String

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 12) {
            ForEach(Format.colors, id: \.self) { value in
                Button {
                    color = value
                } label: {
                    Circle()
                        .fill(Color(hexText: value))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if value.lowercased() == color.lowercased() {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(value)
            }
        }
        .padding(.vertical, 4)
    }
}
