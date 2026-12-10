import AppIntents
import Foundation

/// Siri and Shortcuts: a task from a sentence, read as the quick add reads it (a MatDo list: by MatDo), into the list shown or the one named.
struct AddTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Add a task"
    static var description = IntentDescription("Adds a task to MatDo, read as the quick add reads it: dates, times, repetitions, #project, @label, p1–p4.")

    @Parameter(title: "Task", requestValueDialog: "What should MatDo add?")
    var text: String

    @Parameter(title: "List")
    var list: ListEntity?

    init() {}

    init(text: String, list: ListEntity? = nil) {
        self.text = text
        self.list = list
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        guard let store = list.flatMap({ model.stores[$0.id] }) ?? model.current else {
            throw AddTaskError.noList
        }

        guard let id = store.quickAdd(text) else {
            throw AddTaskError.empty
        }

        await store.flush()
        let title = store.data.tasks[id]?.content ?? text
        await store.sync()
        return .result(dialog: "Added “\(title)” to \(store.connection.name).")
    }
}

enum AddTaskError: Error, CustomLocalizedStringResourceConvertible {
    case noList
    case empty

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noList: return "Open MatDo once and start a list first."
        case .empty: return "The task has no text."
        }
    }
}

struct MatDoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTaskIntent(), phrases: [
            "Add a task to \(.applicationName)",
            "New task in \(.applicationName)",
        ], shortTitle: "Add task", systemImageName: "plus.circle")
        AppShortcut(intent: OpenTodayIntent(), phrases: [
            "Show today in \(.applicationName)",
            "What is due today in \(.applicationName)",
        ], shortTitle: "Today", systemImageName: "star")
    }

    static var shortcutTileColor: ShortcutTileColor = .red
}
