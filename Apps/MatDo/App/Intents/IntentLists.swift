import AppIntents
import Foundation
import MatKit

// Siri, Shortcuts and Spotlight: the intents of the app run in the app's process (iOS starts it in the background when it is not running – nothing is
// shown), so they read and change the lists through the same stores as the app: a list on this iPhone at once, a ThixCloud or MatDo list too, its sync
// (the queue of MatDo, the dirty records of ThixCloud) takes it to the server – a moment later or when the network is back.

/// The lists the intents see: the app's stores (the tests give their own).
@MainActor
struct IntentLists {
    var stores: [ListStore]
    var currentID: String?

    /// The tests set it; else the app's lists.
    static var override: IntentLists?
    /// How long an intent waits for the sync of a change (offline it gives up and the change waits on the iPhone).
    static var syncWait: Double = 6

    static var live: IntentLists {
        if let override { return override }
        let model = AppModel.shared
        return IntentLists(stores: model.connections.compactMap { model.stores[$0.id] }, currentID: model.currentID)
    }

    /// The list with that id, nil: the one the app shows.
    func store(_ id: String?) -> ListStore? {
        if let id {
            return stores.first { $0.connection.id == id }
        }

        return stores.first { $0.connection.id == currentID } ?? stores.first
    }

    /// Only that list, or every list (nil).
    func stores(_ id: String?) -> [ListStore] {
        guard let id else { return stores }
        return stores.filter { $0.connection.id == id }
    }

    /// Saved on the iPhone, then a short wait for the sync (MatDo's numbers of what was made, the cloud): offline the change waits in the list.
    static func settle(_ store: ListStore) async {
        await store.flush()
        if !store.isUnsynced {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let once = Once(continuation)
                Task { @MainActor in
                    await store.sync()
                    once.resume()
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(syncWait * 1_000_000_000))
                    once.resume()
                }
            }

            await store.flush()
        }

        changed()
    }

    /// The widgets, the reminders and Siri's names after a change (not in the tests: their lists are not the app's).
    static func changed() {
        guard override == nil else { return }
        WidgetSync.shared.update()
        Reminders.shared.schedule()
    }

    @MainActor
    private final class Once {
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) {
            self.continuation = continuation
        }

        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }
}

/// What a shortcut cannot do – said in the language of the app.
enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case noList
    case empty
    case listGone
    case taskGone
    case projectElsewhere(String)
    case sectionElsewhere
    case notATeamProject
    case unreadableRepetition(String)
    case readOnly

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noList: return "Open MatDo once and start a list first."
        case .empty: return "The task has no text."
        case .listGone: return "This list is not on this iPhone any more."
        case .taskGone: return "This task is not in MatDo any more."
        case .projectElsewhere(let list): return "The project belongs to the list \(list)."
        case .sectionElsewhere: return "The section belongs to another project."
        case .notATeamProject: return "Only a task of a team project of a MatDo can be assigned."
        case .unreadableRepetition(let text): return "MatDo cannot read “\(text)” as a repetition."
        case .readOnly: return "A newer MatDo made this task: it can only be changed there."
        }
    }
}

/// The ids of the entities: `<list>|<record>` (a section `<list>|<project>|<section>`). Ids of lists and records never hold a "|".
enum EntityID {
    static func make(_ parts: String...) -> String {
        parts.joined(separator: "|")
    }

    static func split(_ id: String, _ count: Int = 2) -> [String] {
        id.split(separator: "|", maxSplits: count - 1, omittingEmptySubsequences: false).map(String.init)
    }
}

extension ListStore {
    /// The name of a project as the app shows it (the inbox in the language of the app).
    func projectName(_ id: String?) -> String {
        guard let project = id.flatMap({ data.projects[$0] }) else { return String(localized: "Inbox") }
        return project.isInbox ? String(localized: "Inbox") : project.name
    }
}
