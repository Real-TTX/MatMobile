import MatKit
import SwiftUI

/// Projekte, as the menu of MatDo's web: the favourites, my projects (the inbox first), the projects of each team (a MatDo list), the teams, the labels,
/// the filters, Erledigt and the archive. A project or a label is changed by its context menu (edit, favourite, archive, delete).
struct ProjectsView: View {
    let store: ListStore
    @State private var newProject = false
    @State private var newLabel = false
    @State private var editingProject: DoProject?
    @State private var editingLabel: DoLabel?
    @State private var showArchive = false

    var body: some View {
        let projects = store.index.projects
        let favorites = projects.filter { $0.isFavorite && !$0.isInbox }
        let favoriteLabels = store.index.labels.filter(\.isFavorite)
        let personal = ProjectTree.ordered(projects.filter { $0.teamId == nil })
        List {
            if store.state != .ok && store.state != .idle {
                SyncBanner(store: store)
            }

            if !favorites.isEmpty || !favoriteLabels.isEmpty {
                Section {
                    ForEach(favorites) { project in projectLink(project) }
                    ForEach(favoriteLabels) { label in labelLink(label) }
                } header: {
                    Text("Favourites")
                }
            }

            Section {
                ForEach(personal) { project in projectLink(project) }
                Button {
                    newProject = true
                } label: {
                    Label("Add project", systemImage: "plus")
                }
                .accessibilityIdentifier("addProject")
            } header: {
                Text("My projects")
            }

            ForEach(store.teamsOfProjects, id: \.id) { team in
                let mine = ProjectTree.ordered(projects.filter { $0.teamId == team.id })
                if !mine.isEmpty {
                    Section {
                        ForEach(mine) { project in projectLink(project) }
                    } header: {
                        HStack {
                            Label(team.name, systemImage: "person.2")
                            Spacer()
                            if store.managesTeams {
                                NavigationLink {
                                    TeamView(store: store, team: MatDoTeam(id: team.id, name: team.name))
                                } label: {
                                    Image(systemName: "gearshape")
                                }
                                .accessibilityLabel(String(localized: "Manage team \(team.name)"))
                            }
                        }
                    }
                }
            }

            if store.managesTeams {
                Section {
                    NavigationLink {
                        TeamsView(store: store)
                    } label: {
                        Label("Teams", systemImage: "person.2")
                    }
                    .accessibilityIdentifier("teams")
                } header: {
                    Text("Collaboration")
                }
            }

            Section {
                ForEach(store.index.labels) { label in labelLink(label) }
                Button {
                    newLabel = true
                } label: {
                    Label("Add label", systemImage: "plus")
                }
                .accessibilityIdentifier("addLabel")
            } header: {
                Text("Labels")
            }

            Section {
                ForEach(TaskFilter.presets(for: store)) { filter in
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

            if !store.index.archived.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showArchive) {
                        ForEach(store.index.archived) { project in projectLink(project) }
                    } label: {
                        Label(String(localized: "Archive (\(store.index.archived.count))"), systemImage: "archivebox")
                    }
                    .accessibilityIdentifier("archive")
                }
            }
        }
        .matReadableWidth()
        .navigationTitle(String(localized: "Projects"))
        .refreshable { await store.sync() }
        .sheet(isPresented: $newProject) {
            ProjectEditor(store: store, project: nil)
        }
        .sheet(isPresented: $newLabel) {
            LabelEditor(store: store, label: nil)
        }
        .sheet(item: $editingProject) { project in
            ProjectEditor(store: store, project: project)
        }
        .sheet(item: $editingLabel) { label in
            LabelEditor(store: store, label: label)
        }
    }

    private func projectLink(_ project: DoProject) -> some View {
        NavigationLink {
            ProjectTasksView(store: store, projectID: project.id)
        } label: {
            ProjectRow(project: project, count: count(project.id), showTeam: false, depth: ProjectTree.depth(of: project, in: store.data.projects))
        }
        .accessibilityIdentifier("project")
        .contextMenu {
            if !project.isInbox && !project.isReadOnly {
                Button {
                    editingProject = project
                } label: {
                    Label("Edit project", systemImage: "pencil")
                }

                Button {
                    store.updateProject(project.id, ["isFavorite": .bool(!project.isFavorite)])
                } label: {
                    Label(project.isFavorite ? String(localized: "Remove from favourites") : String(localized: "Add to favourites"),
                          systemImage: project.isFavorite ? "star.slash" : "star")
                }

                Button {
                    store.updateProject(project.id, ["isArchived": .bool(!project.isArchived)])
                } label: {
                    Label(project.isArchived ? String(localized: "Restore from the archive") : String(localized: "Archive"),
                          systemImage: project.isArchived ? "tray.and.arrow.up" : "archivebox")
                }
            }
        }
    }

    private func labelLink(_ label: DoLabel) -> some View {
        NavigationLink {
            LabelTasksView(store: store, labelID: label.id)
        } label: {
            HStack {
                Image(systemName: "tag.fill")
                    .foregroundStyle(Color(hexText: label.color))
                Text(label.name)
                if label.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
                Spacer()
                let open = store.index.open.filter { $0.labels.contains(label.id) }.count
                if open > 0 {
                    Text("\(open)")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("label")
        .contextMenu {
            Button {
                editingLabel = label
            } label: {
                Label("Edit label", systemImage: "pencil")
            }

            Button {
                store.updateLabel(label.id, ["isFavorite": .bool(!label.isFavorite)])
            } label: {
                Label(label.isFavorite ? String(localized: "Remove from favourites") : String(localized: "Add to favourites"),
                      systemImage: label.isFavorite ? "star.slash" : "star")
            }

            Button(role: .destructive) {
                store.deleteLabel(label.id)
            } label: {
                Label("Delete label", systemImage: "trash")
            }
        }
    }

    private func count(_ projectID: String) -> Int {
        store.index.open.filter { $0.projectId == projectID }.count
    }
}

/// Sub-projects (a project with a parent, MatDo's `parentId`): under their parent, indented.
enum ProjectTree {
    static func ordered(_ projects: [DoProject]) -> [DoProject] {
        let ids = Set(projects.map(\.id))
        var out: [DoProject] = []
        func walk(_ parent: String?, _ depth: Int) {
            for project in projects where (parent == nil ? project.parentId.map { !ids.contains($0) } ?? true : project.parentId == parent) {
                guard !out.contains(where: { $0.id == project.id }), depth < 8 else { continue }
                out.append(project)
                walk(project.id, depth + 1)
            }
        }

        walk(nil, 0)
        return out + projects.filter { p in !out.contains { $0.id == p.id } }
    }

    static func depth(of project: DoProject, in all: [String: DoProject]) -> Int {
        var depth = 0
        var current = project.parentId
        var seen: Set<String> = [project.id]
        while let id = current, seen.insert(id).inserted, let parent = all[id], depth < 8 {
            depth += 1
            current = parent.parentId
        }

        return depth
    }

    /// The projects that may be the parent of this one: not itself, nothing below it, not the inbox, the same team.
    static func parents(for project: DoProject?, teamID: String?, in all: [String: DoProject]) -> [DoProject] {
        all.values.filter { candidate in
            guard !candidate.isInbox, !candidate.isArchived, candidate.teamId == teamID, candidate.id != project?.id else { return false }
            guard let project else { return true }
            var current = candidate.parentId
            var seen: Set<String> = []
            while let id = current, seen.insert(id).inserted {
                if id == project.id { return false }
                current = all[id]?.parentId
            }

            return true
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct ProjectRow: View {
    let project: DoProject
    let count: Int
    var showTeam = true
    var depth = 0

    var body: some View {
        HStack(spacing: 12) {
            if depth > 0 {
                Color.clear.frame(width: CGFloat(depth) * 18, height: 1)
            }

            Image(systemName: project.isInbox ? "tray.fill" : project.teamId != nil ? "person.2.fill" : "circle.fill")
                .font(project.isInbox || project.teamId != nil ? .body : .caption)
                .foregroundStyle(project.isInbox ? MatTheme.doRedText : Color(hexText: project.color))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.isInbox ? String(localized: "Inbox") : project.name)
                if showTeam, let team = project.teamName {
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

/// A new project or the one edited (as MatDo's page of a project): name, colour of MatDo's palette, favourite, archived, and on a MatDo server the team
/// it belongs to (personal or one of the person's teams; changing it takes the assignees off its tasks, as MatDo does).
struct ProjectEditor: View {
    let store: ListStore
    let project: DoProject?
    /// A new project of this team (from the page of a team).
    var team: (id: String, name: String)?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "#246fe0"
    @State private var favorite = false
    @State private var archived = false
    @State private var teamID: String?
    @State private var parentID: String?
    @State private var teams: [(id: String, name: String)] = []
    @State private var confirmTeam = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("projectName")
                    Toggle("Favourite", isOn: $favorite)
                    if project != nil {
                        Toggle("Archived", isOn: $archived)
                            .accessibilityIdentifier("projectArchived")
                    }

                    let parents = ProjectTree.parents(for: project, teamID: teamID, in: store.data.projects)
                    if !parents.isEmpty || parentID != nil {
                        Picker(selection: $parentID) {
                            Text("None").tag(String?.none)
                            ForEach(parents) { Text($0.name).tag(String?.some($0.id)) }
                        } label: {
                            Label("Inside project", systemImage: "folder")
                        }
                        .accessibilityIdentifier("projectParent")
                    }
                }

                if store.isMatDo && (!teams.isEmpty || teamID != nil) {
                    Section {
                        Picker(selection: $teamID) {
                            Text("Personal – only me").tag(String?.none)
                            ForEach(teams, id: \.id) { team in
                                Text(String(localized: "Team \(team.name)")).tag(String?.some(team.id))
                            }
                        } label: {
                            Label("Shared with", systemImage: "person.2")
                        }
                        .accessibilityIdentifier("projectTeam")
                    } footer: {
                        Text("Every member of the team sees and changes a team project; its tasks can be assigned to them.")
                    }
                }

                Section("Colour") {
                    ColorChoice(color: $color)
                }
            }
            .matReadableWidth()
            .navigationTitle(project == nil ? String(localized: "New project") : String(localized: "Edit project"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let project, project.teamId != teamID, store.data.tasks.values.contains(where: { $0.projectId == project.id && $0.assigneeId != nil }) {
                            confirmTeam = true
                        } else {
                            save()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("saveProject")
                }
            }
            .confirmationDialog(String(localized: "Move the project?"), isPresented: $confirmTeam, titleVisibility: .visible) {
                Button("Move") { save() }
            } message: {
                Text("Its tasks lose their assignees and the people who take turns.")
            }
            .onAppear {
                if let project {
                    name = project.name
                    color = project.color
                    favorite = project.isFavorite
                    archived = project.isArchived
                    teamID = project.teamId
                    parentID = project.parentId
                } else {
                    teamID = team?.id
                }

                teams = store.teamsOfProjects
                if let team, !teams.contains(where: { $0.id == team.id }) {
                    teams.append(team)
                }
            }
            .onChange(of: teamID) { _, team in
                // a parent is a project of the same team
                if let parent = parentID, store.data.projects[parent]?.teamId != team {
                    parentID = nil
                }
            }
            .task {
                // every team of the person, also one without a project yet
                if store.managesTeams, let api = store.api, let all = try? await api.teams() {
                    teams = all.map { (id: $0.id, name: $0.name) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let chosen = teamID.flatMap { id in teams.first { $0.id == id } }
        if let project {
            var changes: [String: JSONValue] = ["name": .string(trimmed), "color": .string(color), "isFavorite": .bool(favorite), "isArchived": .bool(archived)]
            if project.parentId != parentID {
                changes["parentId"] = .optional(parentID)
            }

            if store.isMatDo && project.teamId != teamID {
                changes["teamId"] = .optional(teamID)
                changes["teamName"] = .optional(chosen?.name)
            }

            store.updateProject(project.id, changes)
        } else {
            let id = store.addProject(name: trimmed, color: color, favorite: favorite, team: store.isMatDo ? chosen : nil)
            if let parentID {
                store.updateProject(id, ["parentId": .string(parentID)])
            }
        }

        dismiss()
    }
}

/// A new label or the one edited: name (one word – spaces become "-", as MatDo), colour, favourite.
struct LabelEditor: View {
    let store: ListStore
    let label: DoLabel?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = "#808080"
    @State private var favorite = false

    var body: some View {
        let clean = name.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .split(separator: " ").joined(separator: "-")
        let taken = store.data.labels.values.contains { $0.id != label?.id && $0.name.caseInsensitiveCompare(clean) == .orderedSame }
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("labelName")
                    Toggle("Favourite", isOn: $favorite)
                } footer: {
                    if taken {
                        Text("You have a label of this name already.")
                            .foregroundStyle(.red)
                    } else if clean != name.trimmingCharacters(in: .whitespaces) && !clean.isEmpty {
                        Text("A label is one word: @\(clean)")
                    }
                }

                Section("Colour") {
                    ColorChoice(color: $color)
                }
            }
            .matReadableWidth()
            .navigationTitle(label == nil ? String(localized: "New label") : String(localized: "Edit label"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let label {
                            store.updateLabel(label.id, ["name": .string(clean), "color": .string(color), "isFavorite": .bool(favorite)])
                        } else {
                            let id = store.addLabel(name: clean, color: color)
                            if favorite {
                                store.updateLabel(id, ["isFavorite": true])
                            }
                        }
                        dismiss()
                    }
                    .disabled(clean.isEmpty || taken)
                    .accessibilityIdentifier("saveLabel")
                }
            }
            .onAppear {
                if let label {
                    name = label.name
                    color = label.color
                    favorite = label.isFavorite
                }
            }
        }
        .presentationDetents([.medium, .large])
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
