import Foundation
import WidgetKit

/// Keeps the widgets' snapshot (`WidgetFeed`) up to date: written a moment after every change of a list and when the list shown changes, then
/// the widgets are reloaded. The check-offs made in a widget are made here through the stores (`apply`).
@MainActor
final class WidgetSync {
    static let shared = WidgetSync()

    private var pending: Task<Void, Never>?
    private var observing = false

    func updateSoon() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            update()
        }
    }

    func update() {
        let model = AppModel.shared
        WidgetFeed.write(Self.snapshot(model.connections.compactMap { model.stores[$0.id] }, current: model.currentID))
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// A check-off in a widget while the app runs: made at once (the extension posts a Darwin notification).
    func observe() {
        guard !observing else { return }
        observing = true
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in AppModel.shared.applyWidgetActions() }
        }, WidgetFeed.actionNotification as CFString, nil, .deliverImmediately)
    }

    static func snapshot(_ stores: [ListStore], current: String?) -> WidgetSnapshot {
        WidgetSnapshot(written: Date(), current: current, lists: stores.map(list))
    }

    /// One list: its open tasks, the dated ones first (nearest first), at most `WidgetFeed.taskLimit`.
    static func list(_ store: ListStore) -> WidgetList {
        let data = store.data
        let index = store.index
        let tasks = index.open.sorted(by: ListIndex.byDue).prefix(WidgetFeed.taskLimit).map { task in
            WidgetTask(id: task.id, content: task.content, due: task.dueDate, time: task.dueTime, priority: task.priority, project: task.projectId,
                       parent: task.parentId, labels: task.labels, recurring: task.recurrence != nil, order: task.sortOrder)
        }

        return WidgetList(id: store.connection.id, name: store.connection.name, kind: store.connection.kind.rawValue, inbox: data.inbox?.id,
                          projects: index.projects.filter { !$0.isInbox }.map { WidgetTag(id: $0.id, name: $0.name, color: $0.color) },
                          labels: index.labels.map { WidgetTag(id: $0.id, name: $0.name, color: $0.color) },
                          tasks: Array(tasks))
    }

    /// Makes the check-offs of the widgets through the stores: only a task still open with the date the widget showed (a repeating task the app
    /// moved on meanwhile is not checked off twice). Answers how many were made.
    @discardableResult
    static func apply(_ actions: [WidgetAction], stores: [String: ListStore]) -> Int {
        var made = 0
        for action in actions {
            guard let store = stores[action.list], let task = store.data.tasks[action.task], !task.isCompleted, task.dueDate == action.due else {
                continue
            }

            store.complete(action.task)
            made += 1
        }

        return made
    }
}
