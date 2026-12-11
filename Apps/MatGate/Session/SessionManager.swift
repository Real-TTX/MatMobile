import Foundation
import Observation

/// The sessions of the app (docs/MATGATE.md › 8) – a STUB of the app's first lane: it only keeps which targets are open, so the library, the tabs and
/// the sidebar work. The session lane fills `Apps/MatGate/Session/` (the backends of MatRemote, rendering, input, reconnecting) and keeps this API:
/// `open(_:)` (one session per target – opening it again shows it), `close(_:)`, `sessions`, `presented` (the full-screen session of the iPhone).
@MainActor
@Observable
final class SessionManager {
    struct Session: Identifiable, Hashable {
        let target: SessionTarget
        let opened: Date

        var id: String { target.id }
    }

    /// Soft caps (a warning above them): 4 sessions on the iPhone, 8 on the iPad.
    static let softCapPhone = 4
    static let softCapPad = 8

    private(set) var sessions: [Session] = []
    /// The session shown full screen on the iPhone (and chosen in the iPad's sidebar).
    var presented: String?

    /// Opens a session, or shows the one of this target that runs. `present: false` (a window of its own on the iPad): it is not also shown in the
    /// window it was opened from.
    @discardableResult
    func open(_ target: SessionTarget, present: Bool = true) -> String {
        if !sessions.contains(where: { $0.id == target.id }) {
            sessions.append(Session(target: target, opened: Date()))
        }
        if present {
            presented = target.id
        }
        return target.id
    }

    func session(_ id: String) -> Session? {
        sessions.first { $0.id == id }
    }

    /// Ends a session ("Trennen").
    func close(_ id: String) {
        sessions.removeAll { $0.id == id }
        if presented == id {
            presented = nil
        }
    }
}
