import MatKit
import SwiftUI

/// The view of a page, as the "Ansicht" of Todoist and the view options of MatDo's web: the order of its tasks and whether what was checked off
/// shows – kept per page on this iPhone (`@AppStorage("view.<page>")`). A project's page adds its layout (list, board, calendar) on top: that is the
/// project's field `view` (FORMAT.md), the same on every device, not a choice of this iPhone.
struct ViewOptions: Equatable, RawRepresentable {
    var sort: TaskSort
    var descending = false
    var showCompleted = false

    init(sort: TaskSort, descending: Bool = false, showCompleted: Bool = false) {
        self.sort = sort
        self.descending = descending
        self.showCompleted = showCompleted
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "|").map(String.init)
        guard parts.count >= 3, let sort = TaskSort(rawValue: parts[0]) else {
            return nil
        }

        self.init(sort: sort, descending: parts[1] == "1", showCompleted: parts[2] == "1")
    }

    var rawValue: String {
        [sort.rawValue, descending ? "1" : "0", showCompleted ? "1" : "0"].joined(separator: "|")
    }

    /// The tasks in the order chosen (manual = the order of the list).
    func sorted(_ tasks: [DoTask]) -> [DoTask] {
        sort.sorted(tasks, descending: descending)
    }

    /// Whether the page shows another order than its own (the button is then filled).
    func differs(from standard: ViewOptions) -> Bool {
        self != standard
    }
}

/// The button "Ansicht" beside the settings: the layout of a project (list, board, calendar), sort by, descending, show completed.
struct ViewMenu: View {
    @Binding var options: ViewOptions
    let standard: ViewOptions
    /// A project's layout (nil on the other pages).
    var layout: Binding<ProjectLayout>?

    var body: some View {
        Menu {
            if let layout {
                Section {
                    Picker(selection: layout) {
                        ForEach(ProjectLayout.allCases) { choice in
                            Label(choice.title, systemImage: choice.icon).tag(choice)
                        }
                    } label: {
                        Label("Layout", systemImage: "square.grid.2x2")
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("viewLayout")
                }
            }

            Section {
                Picker(selection: $options.sort) {
                    ForEach(TaskSort.allCases) { Text($0.title).tag($0) }
                } label: {
                    Label("Sort by", systemImage: "arrow.up.arrow.down")
                }
                .pickerStyle(.menu)

                Toggle(isOn: $options.descending) {
                    Label("Descending", systemImage: "arrow.down")
                }
            }

            Section {
                Toggle(isOn: $options.showCompleted) {
                    Label("Show completed", systemImage: "checkmark.circle")
                }
                .accessibilityIdentifier("viewShowCompleted")
            }

            if options.differs(from: standard) {
                Button {
                    options = standard
                } label: {
                    Label("Back to the default", systemImage: "arrow.counterclockwise")
                }
            }
        } label: {
            Image(systemName: options.differs(from: standard) ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel(String(localized: "View"))
        .accessibilityIdentifier("viewMenu")
    }
}

/// What was checked off, as a section below the open tasks of a page ("Show completed"): every check-off of the tasks given – a repeating task's too,
/// which stays open –, newest first, at most 200; the newest one of a task can be taken back by a swipe.
struct CompletedSection: View {
    let store: ListStore
    var title = String(localized: "Completed")
    /// The check-offs that belong to the page.
    let include: (DoTask, DoCompletion) -> Bool

    var body: some View {
        let entries = store.data.tasks.values
            .flatMap { task in task.completions.filter { include(task, $0) }.map { CompletedView.Entry(completion: $0, task: task) } }
            .sorted { ($0.completion.at ?? .distantPast) > ($1.completion.at ?? .distantPast) }
        Section {
            if entries.isEmpty {
                Text("Nothing completed")
                    .foregroundStyle(.secondary)
            }

            ForEach(entries.prefix(200)) { entry in
                CompletedRow(store: store, entry: entry, showDay: true)
            }
        } header: {
            HStack {
                Text(title)
                Text("\(entries.count)")
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityIdentifier("completedSection")
    }
}

extension DoCompletion {
    /// Checked off on that day (in this iPhone's time zone).
    func isOn(_ day: LocalDate) -> Bool {
        at.map { LocalDate($0) == day } ?? false
    }
}
