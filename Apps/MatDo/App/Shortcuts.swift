import AppIntents
import CoreSpotlight
import Foundation

/// The App Shortcuts of MatDo (Siri, Spotlight, the Shortcuts app – with no setting up): the German phrases are in `Resources/de.lproj/AppShortcuts.strings`.
/// A phrase names at most one parameter, and only an entity or an enum (iOS); Siri learns their names through `updateAppShortcutParameters`.
struct MatDoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTaskIntent(), phrases: [
            "Add a task to \(.applicationName)",
            "New task in \(.applicationName)",
            "Add a task to \(\.$list) in \(.applicationName)",
            "Add a task to the project \(\.$project) in \(.applicationName)",
        ], shortTitle: "Add task", systemImageName: "plus.circle")
        AppShortcut(intent: GetTasksIntent(scope: .today), phrases: [
            "What is due today in \(.applicationName)",
            "What is on today in \(.applicationName)",
            "My tasks for today in \(.applicationName)",
        ], shortTitle: "Due today", systemImageName: "star")
        AppShortcut(intent: GetTasksIntent(scope: .upcoming), phrases: [
            "What is coming up in \(.applicationName)",
            "My upcoming tasks in \(.applicationName)",
        ], shortTitle: "Upcoming", systemImageName: "calendar")
        AppShortcut(intent: GetTasksIntent(scope: .inbox), phrases: [
            "What is in my \(.applicationName) inbox",
        ], shortTitle: "Inbox", systemImageName: "tray")
        AppShortcut(intent: OpenTodayIntent(), phrases: [
            "Show today in \(.applicationName)",
            "Open today in \(.applicationName)",
        ], shortTitle: "Show today", systemImageName: "star.circle")
        AppShortcut(intent: OpenProjectIntent(), phrases: [
            "Show my \(.applicationName) project \(\.$target)",
            "Open \(\.$target) in \(.applicationName)",
            "Open a project in \(.applicationName)",
        ], shortTitle: "Open project", systemImageName: "number")
        AppShortcut(intent: MarkTaskDoneIntent(), phrases: [
            "Complete a task in \(.applicationName)",
            "Check off \(\.$task) in \(.applicationName)",
        ], shortTitle: "Complete a task", systemImageName: "checkmark.circle")
        AppShortcut(intent: RescheduleTaskIntent(), phrases: [
            "Reschedule a task in \(.applicationName)",
            "Move \(\.$task) in \(.applicationName)",
        ], shortTitle: "Reschedule", systemImageName: "calendar.badge.clock")
        AppShortcut(intent: SearchTasksIntent(), phrases: [
            "Search \(.applicationName)",
            "Find a task in \(.applicationName)",
        ], shortTitle: "Search tasks", systemImageName: "magnifyingglass")
    }

    static var shortcutTileColor: ShortcutTileColor = .red
}

/// Spotlight finds the open tasks and the projects of every list (iOS 18: `IndexedEntity`); a tap opens them (`OpenTaskIntent`, `OpenProjectIntent`).
/// Indexed anew when the app goes to the background.
@MainActor
enum SpotlightTasks {
    static let limit = 1000

    static func update() {
        MatDoShortcuts.updateAppShortcutParameters()
        guard #available(iOS 18.0, *) else { return }
        let lists = IntentLists.live
        let tasks = Array(lists.stores.flatMap { store in store.index.open.map { TaskEntity($0, in: store) } }.prefix(limit))
        let projects = ProjectQuery.all(list: nil)
        Task.detached(priority: .utility) {
            let index = CSSearchableIndex.default()
            try? await index.deleteAppEntities(ofType: TaskEntity.self)
            try? await index.deleteAppEntities(ofType: ProjectEntity.self)
            try? await index.indexAppEntities(tasks)
            try? await index.indexAppEntities(projects)
        }
    }
}
