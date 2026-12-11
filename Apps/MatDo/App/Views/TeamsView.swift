import MatKit
import SwiftUI

/// What went wrong with a call of the teams, in the words of the app: MatDo's message, or that the teams need the network.
func teamProblem(_ error: Error) -> String {
    if let api = error as? MatAPIError {
        return api.message
    }

    if error is URLError {
        return String(localized: "No connection to MatDo – the teams need the network.")
    }

    return error.localizedDescription
}

/// Teams (MatDo lists with `teamAdmin`, as the page `/Teams`): the teams of the person, a new one. Teams exist only on a MatDo server – a list on
/// this iPhone or in ThixCloud has none, so this page is never offered there.
struct TeamsView: View {
    let store: ListStore
    @State private var teams: [MatDoTeam] = []
    @State private var loaded = false
    @State private var problem: String?
    @State private var creating = false

    var body: some View {
        List {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if !teams.isEmpty {
                Section {
                    ForEach(teams) { team in
                        NavigationLink {
                            TeamView(store: store, team: team)
                        } label: {
                            TeamRow(team: team)
                        }
                        .accessibilityIdentifier("team")
                    }
                } footer: {
                    Text("Every member sees and changes the projects of a team; its tasks can be assigned to members.")
                }
            }
        }
        .matReadableWidth()
        .overlay {
            if loaded && teams.isEmpty && problem == nil {
                ContentUnavailableView {
                    Label("No teams yet", systemImage: "person.2")
                } description: {
                    Text("A team shares projects with people who have an account on this MatDo.")
                } actions: {
                    Button("New team") { creating = true }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("newTeamFirst")
                }
            }
        }
        .navigationTitle(String(localized: "Teams"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    creating = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(String(localized: "New team"))
                .accessibilityIdentifier("newTeam")
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $creating) {
            TeamEditor(store: store, team: nil) { _ in
                Task { await load() }
            }
        }
    }

    private func load() async {
        guard let api = store.api else { return }
        do {
            teams = try await api.teams()
            problem = nil
        } catch {
            problem = teamProblem(error)
        }

        loaded = true
    }
}

struct TeamRow: View {
    let team: MatDoTeam

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.2.fill")
                .foregroundStyle(Color(hexText: team.color))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(team.name)
                Text(team.isOwner ? String(localized: "Owner · members: \(team.members) · projects: \(team.projects)")
                                  : String(localized: "Member · members: \(team.members) · projects: \(team.projects)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One team (as `/Teams/Members`): its members – an owner adds people by the address of their account, changes roles and removes members –, its
/// projects, the cleaning plan, changing and deleting it (an owner), leaving it (every member but the last owner).
struct TeamView: View {
    let store: ListStore
    @State var team: MatDoTeam
    @Environment(\.dismiss) private var dismiss
    @State private var members: [MatDoTeamMember] = []
    @State private var problem: String?
    @State private var adding = false
    @State private var email = ""
    @State private var editing = false
    @State private var newProject = false
    @State private var confirmDelete = false
    @State private var confirmLeave = false
    @State private var removing: MatDoTeamMember?
    @State private var busy = false

    var body: some View {
        let projects = store.data.projects.values.filter { $0.teamId == team.id && !$0.isArchived }
            .sorted { $0.sortOrder == $1.sortOrder ? $0.name < $1.name : $0.sortOrder < $1.sortOrder }
        List {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("teamProblem")
                }
            }

            if let description = team.description, !description.isEmpty {
                Section {
                    Text(description)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(members) { member in
                    MemberRow(member: member)
                        .swipeActions {
                            if team.isOwner && !member.isMe {
                                Button {
                                    removing = member
                                } label: {
                                    Label("Remove", systemImage: "person.badge.minus")
                                }
                                .tint(.red)
                            }
                        }
                        .contextMenu {
                            if team.isOwner {
                                Button {
                                    run { try await api.setTeamRole(team.id, member: member.id, owner: !member.isOwner) }
                                } label: {
                                    Label(member.isOwner ? String(localized: "Make member") : String(localized: "Make owner"),
                                          systemImage: member.isOwner ? "person" : "crown")
                                }

                                if !member.isMe {
                                    Button(role: .destructive) {
                                        removing = member
                                    } label: {
                                        Label("Remove from the team", systemImage: "person.badge.minus")
                                    }
                                }
                            }
                        }
                }

                if team.isOwner {
                    Button {
                        email = ""
                        adding = true
                    } label: {
                        Label("Add member", systemImage: "person.badge.plus")
                    }
                    .accessibilityIdentifier("addMember")
                }
            } header: {
                Text("Members")
            } footer: {
                if team.isOwner {
                    Text("People are added by the address of their account on this MatDo.")
                }
            }

            Section {
                ForEach(projects) { project in
                    NavigationLink {
                        ProjectTasksView(store: store, projectID: project.id)
                    } label: {
                        ProjectRow(project: project, count: store.index.open.filter { $0.projectId == project.id }.count, showTeam: false)
                    }
                }

                Button {
                    newProject = true
                } label: {
                    Label("New team project", systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("newTeamProject")
            } header: {
                Text("Projects")
            }

            Section {
                NavigationLink {
                    PutzplanView(store: store, team: team)
                } label: {
                    Label("Cleaning plan", systemImage: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("putzplan")
            } footer: {
                Text("Repeating tasks that go round the members in turn, week by week.")
            }

            Section {
                if let me = members.first(where: \.isMe), !(me.isOwner && members.filter(\.isOwner).count == 1) {
                    Button("Leave the team", role: .destructive) { confirmLeave = true }
                }

                if team.isOwner {
                    Button("Delete team", role: .destructive) { confirmDelete = true }
                        .accessibilityIdentifier("deleteTeam")
                }
            } footer: {
                if team.isOwner {
                    Text("Deleting the team keeps its projects: they become your own.")
                }
            }
        }
        .matReadableWidth()
        .disabled(busy)
        .navigationTitle(team.name)
        .toolbar {
            if team.isOwner {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") { editing = true }
                        .accessibilityIdentifier("editTeam")
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .alert(String(localized: "Add member"), isPresented: $adding) {
            TextField("Address of the account", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("memberEmail")
            Button("Add") {
                let address = email.trimmingCharacters(in: .whitespaces)
                run { try await api.addTeamMember(team.id, email: address) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The person needs an account on this MatDo with exactly this address.")
        }
        .confirmationDialog(String(localized: "Remove “\(removing?.name ?? "")” from the team?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let member = removing {
                    run {
                        try await api.removeTeamMember(team.id, member: member.id)
                        return try await api.teamMembers(team.id)
                    }
                }
                removing = nil
            }
        } message: {
            Text("Tasks assigned to them lose the assignee.")
        }
        .confirmationDialog(String(localized: "Leave “\(team.name)”?"), isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave the team", role: .destructive) {
                guard let me = members.first(where: \.isMe), let api = store.api else { return }
                busy = true
                Task {
                    do {
                        try await api.removeTeamMember(team.id, member: me.id)
                        await store.sync()
                        dismiss()
                    } catch {
                        problem = teamProblem(error)
                    }
                    busy = false
                }
            }
        } message: {
            Text("You no longer see its projects.")
        }
        .confirmationDialog(String(localized: "Delete “\(team.name)”?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete team", role: .destructive) {
                guard let api = store.api else { return }
                busy = true
                Task {
                    do {
                        try await api.deleteTeam(team.id)
                        await store.sync()
                        dismiss()
                    } catch {
                        problem = teamProblem(error)
                    }
                    busy = false
                }
            }
        } message: {
            Text("Its projects become your own projects; the other members no longer see them.")
        }
        .sheet(isPresented: $editing) {
            TeamEditor(store: store, team: team) { changed in
                if let changed { team = changed }
                Task { await store.sync() }
            }
        }
        .sheet(isPresented: $newProject) {
            ProjectEditor(store: store, project: nil, team: (team.id, team.name))
        }
    }

    private var api: MatDoAPI {
        store.api ?? MatDoAPI(server: URL(string: "https://invalid")!, token: nil)
    }

    private func load() async {
        guard let api = store.api else { return }
        do {
            members = try await api.teamMembers(team.id)
            if let fresh = try await api.teams().first(where: { $0.id == team.id }) {
                team = fresh
            }

            problem = nil
        } catch {
            problem = teamProblem(error)
        }
    }

    /// A change of the members: the list as MatDo answers it, then the list of tasks (assignees may have gone).
    private func run(_ work: @escaping () async throws -> [MatDoTeamMember]) {
        busy = true
        Task {
            do {
                members = try await work()
                problem = nil
                if let fresh = try? await api.teams().first(where: { $0.id == team.id }) {
                    team = fresh
                }

                await store.sync()
            } catch {
                problem = teamProblem(error)
            }

            busy = false
        }
    }
}

struct MemberRow: View {
    let member: MatDoTeamMember

    var body: some View {
        HStack(spacing: 12) {
            Text(initials)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(MatTheme.doRed))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(member.name)
                    if member.isMe {
                        Text("(you)")
                            .foregroundStyle(.secondary)
                    }
                }

                Text(member.email)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()
            Text(member.isOwner ? String(localized: "Owner") : String(localized: "Member"))
                .font(.caption)
                .foregroundStyle(member.isOwner ? MatTheme.doRedText : .secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("member")
    }

    private var initials: String {
        let parts = member.name.split(separator: " ").prefix(2).compactMap(\.first)
        return parts.isEmpty ? "?" : String(parts).uppercased()
    }
}

/// A new team or the one changed: name, description, colour (MatDo's palette).
struct TeamEditor: View {
    let store: ListStore
    let team: MatDoTeam?
    var saved: (MatDoTeam?) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var color = "#d03d33"
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("teamName")
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(1...4)
                }

                Section("Colour") {
                    ColorChoice(color: $color)
                }

                if let problem {
                    Section {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
            }
            .matReadableWidth()
            .disabled(busy)
            .navigationTitle(team == nil ? String(localized: "New team") : String(localized: "Edit team"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                        .accessibilityIdentifier("saveTeam")
                }
            }
            .onAppear {
                if let team {
                    name = team.name
                    description = team.description ?? ""
                    color = team.color
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let api = store.api else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        Task {
            do {
                let result: MatDoTeam?
                if let team {
                    result = try await api.updateTeam(team.id, name: trimmed, description: text.isEmpty ? nil : text, color: color)
                } else {
                    result = try await api.createTeam(name: trimmed, description: text.isEmpty ? nil : text, color: color)
                }

                saved(result)
                dismiss()
            } catch {
                problem = teamProblem(error)
            }

            busy = false
        }
    }
}

/// The cleaning plan of a team ("Putzplan", as `/Teams/Putzplan`): a week, person by person, of the repeating tasks that go round – whose turn it is,
/// the check-off of the one due now, what was done already (and by whom); the weeks ahead are a preview of the rotation.
struct PutzplanView: View {
    let store: ListStore
    let team: MatDoTeam
    @State private var week: LocalDate?
    @State private var plan: TeamPlan?
    @State private var problem: String?

    var body: some View {
        let monday = Self.monday(of: LocalDate.today())
        List {
            Section {
                HStack {
                    Button {
                        move(-7)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel(String(localized: "Week before"))
                    Spacer()
                    VStack(spacing: 2) {
                        Text(plan.map { DayText.format($0.weekStart, "d MMM") + " – " + DayText.withYear($0.weekEnd) } ?? " ")
                            .font(.headline)
                        if let start = plan?.weekStart, start != monday {
                            Button("This week") { week = nil; reload() }
                                .font(.caption)
                        } else {
                            Text("This week")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        move(7)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .accessibilityLabel(String(localized: "Week after"))
                }
                .buttonStyle(.borderless)
            }

            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let plan {
                ForEach(plan.members) { member in
                    let entries = plan.entries(of: member)
                    Section {
                        if entries.isEmpty {
                            Text("Nothing this week")
                                .foregroundStyle(.secondary)
                        }

                        ForEach(entries) { entry in
                            PlanRow(store: store, entry: entry) { reloadAfterCheck() }
                        }
                    } header: {
                        Text(member.isMe ? String(localized: "\(member.name) (you)") : member.name)
                    }
                }

                if !plan.unassigned.isEmpty {
                    Section("No one yet") {
                        ForEach(plan.unassigned) { entry in
                            PlanRow(store: store, entry: entry) { reloadAfterCheck() }
                        }
                    }
                }
            }
        }
        .matReadableWidth()
        .overlay {
            if let plan, !plan.anyPlan {
                ContentUnavailableView {
                    Label("No cleaning plan yet", systemImage: "arrow.triangle.2.circlepath")
                } description: {
                    Text("Give a repeating task of a team project the people who take turns – on the page of the task, under “Takes turns”.")
                }
            }
        }
        .navigationTitle(String(localized: "Cleaning plan"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    static func monday(of day: LocalDate) -> LocalDate {
        day.adding(days: -((day.weekday + 6) % 7))
    }

    private func move(_ days: Int) {
        week = (plan?.weekStart ?? Self.monday(of: LocalDate.today())).adding(days: days)
        reload()
    }

    private func reload() {
        Task { await load() }
    }

    private func reloadAfterCheck() {
        Task {
            await store.sync()
            await load()
        }
    }

    private func load() async {
        guard let api = store.api else { return }
        do {
            plan = try await api.plan(team: team.id, from: week)
            problem = nil
        } catch {
            problem = teamProblem(error)
        }
    }
}

private struct PlanRow: View {
    @Environment(\.openTask) private var openTask
    let store: ListStore
    let entry: TeamPlan.Entry
    let checked: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if entry.done {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
            } else if entry.isNext {
                Button {
                    store.complete(entry.taskId)
                    checked()
                } label: {
                    CheckCircle(priority: store.data.tasks[entry.taskId]?.priority ?? 4, done: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Complete"))
                .accessibilityIdentifier("planCheck")
            } else {
                Image(systemName: "circle.dashed")
                    .foregroundStyle(.tertiary)
                    .font(.title3)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.content)
                    .strikethrough(entry.done)
                    .foregroundStyle(entry.done ? .secondary : .primary)
                HStack(spacing: 6) {
                    Text(DayText.format(entry.date, "EEE d MMM"))
                    Text(entry.projectName)
                    if entry.done, let by = entry.doneBy {
                        Text(String(localized: "done by \(by)"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if store.data.tasks[entry.taskId] != nil {
                openTask(entry.taskId)
            }
        }
    }
}

/// The people a repeating task of a team project goes round in turn (the rotation, "Putzplan"): the members chosen, in order – moved by dragging.
struct RotationPicker: View {
    let members: [(id: String, name: String)]
    @Binding var chosen: [String]

    var body: some View {
        List {
            Section {
                ForEach(chosen, id: \.self) { id in
                    HStack {
                        Text("\((chosen.firstIndex(of: id) ?? 0) + 1).")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(members.first { $0.id == id }?.name ?? id)
                        Spacer()
                        Button {
                            chosen.removeAll { $0 == id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Remove"))
                    }
                }
                .onMove { from, to in chosen.move(fromOffsets: from, toOffset: to) }
            } header: {
                Text("In turn")
            } footer: {
                Text("Each check-off hands the task to the next person; after the last one it starts again.")
            }

            let others = members.filter { !chosen.contains($0.id) }
            if !others.isEmpty {
                Section("Members") {
                    ForEach(others, id: \.id) { member in
                        Button {
                            chosen.append(member.id)
                        } label: {
                            Label(member.name, systemImage: "plus.circle")
                        }
                    }
                }
            }
        }
        .matReadableWidth()
        .environment(\.editMode, .constant(.active))
        .navigationTitle(String(localized: "Takes turns"))
    }
}
