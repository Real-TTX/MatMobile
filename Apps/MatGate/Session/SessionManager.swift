import Foundation
import MatRemoteCore
import Network
import Observation
import UIKit

/// The sessions of the app (docs/MATGATE.md › 8), one for the app and every window: one `SessionModel` per target (opening it again shows the one
/// that runs), kept while views come and go (a tab of the iPad, a window of its own, the phone's full screen), so a session keeps running behind the
/// library. Soft caps: 4 sessions on a phone, 8 on an iPad – above them a warning, nothing refused. It tells the sessions when the app leaves and
/// comes back (a background task for the half minute iOS gives) and when the device's network changes.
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
    /// More sessions than the soft cap are open: the warning shown once (cleared by the view).
    var capWarning: String?
    /// The network costs (cellular, a hotspot): a session on Matgate starts with the quality "low".
    private(set) var networkIsExpensive = false

    /// How sessions reach the app (set by `AppModel`; the tests give their own).
    @ObservationIgnored var context: SessionContext?
    /// The soft cap of this device.
    @ObservationIgnored var softCap = UIDevice.current.userInterfaceIdiom == .pad ? SessionManager.softCapPad : SessionManager.softCapPhone

    private var models: [String: SessionModel] = [:]
    /// The terminals (SSH): a model of their own, kept the same way.
    private var terminals: [String: TerminalModel] = [:]
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var pathSignature: String?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var inBackground = false

    init(context: SessionContext? = nil) {
        self.context = context
    }

    /// Opens a session, or shows the one of this target that runs. `present: false` (a window of its own on the iPad): it is not also shown in the
    /// window it was opened from.
    @discardableResult
    func open(_ target: SessionTarget, present: Bool = true) -> String {
        if target.protocolKind.isTerminal {
            openTerminal(target)
        } else if models[target.id] == nil, let context {
            let model = SessionModel(target: target, context: context)
            models[target.id] = model
            sessions.append(Session(target: target, opened: model.opened))
            if sessions.count > softCap {
                capWarning = String(localized: "\(sessions.count) sessions are open. Each one costs memory, battery and data – end the ones you no longer need.")
            }
            model.startSoon()
            watchNetwork()
        } else if let model = models[target.id], model.phase == .ended || model.phase == .suspended {
            // opened again after it ended: connect again
            model.reconnect()
        }
        if present {
            presented = target.id
        }
        return target.id
    }

    func session(_ id: String) -> Session? {
        sessions.first { $0.id == id }
    }

    /// The model of a session (its picture, state and input).
    func model(_ id: String) -> SessionModel? {
        models[id]
    }

    /// The terminal of a session (an SSH connection).
    func terminal(_ id: String) -> TerminalModel? {
        terminals[id]
    }

    private func openTerminal(_ target: SessionTarget) {
        if let terminal = terminals[target.id] {
            if terminal.phase == .ended || terminal.phase == .suspended { terminal.reconnect() }
            return
        }
        guard let context else { return }
        let terminal = TerminalModel(target: target, context: context)
        terminals[target.id] = terminal
        sessions.append(Session(target: target, opened: terminal.opened))
        if sessions.count > softCap {
            capWarning = String(localized: "\(sessions.count) sessions are open. Each one costs memory, battery and data – end the ones you no longer need.")
        }
        terminal.startSoon()
    }

    /// Ends a session ("Trennen").
    func close(_ id: String) {
        models[id]?.close()
        terminals[id]?.close()
        terminals[id] = nil
        models[id] = nil
        sessions.removeAll { $0.id == id }
        if presented == id {
            presented = nil
        }
        if sessions.isEmpty {
            monitor?.cancel()
            monitor = nil
            pathSignature = nil
        }
    }

    // MARK: - the app's life

    /// The app went to the background: keys let go, nothing drawn; iOS gives about half a minute, then the sessions close and connect again on
    /// return.
    func enterBackground() {
        guard !inBackground else { return }
        inBackground = true
        guard !models.isEmpty || !terminals.isEmpty else { return }
        for terminal in terminals.values { terminal.enterBackground() }
        for model in models.values { model.enterBackground() }
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "MatGate sessions") { [weak self] in
                MainActor.assumeIsolated {
                    self?.backgroundExpired()
                }
            }
        }
    }

    func enterForeground() {
        guard inBackground else { return }
        inBackground = false
        endBackgroundTask()
        for model in models.values { model.enterForeground() }
        for terminal in terminals.values { terminal.enterForeground() }
    }

    /// iOS's time is up.
    func backgroundExpired() {
        for model in models.values { model.backgroundExpired() }
        for terminal in terminals.values { terminal.backgroundExpired() }
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    /// The path of the device changed (an interface came or went): every live session connects again.
    func networkChanged() {
        for model in models.values where model.isLive { model.networkChanged() }
    }

    private func watchNetwork() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            // the interface the traffic takes (the first one is the preferred): mobile data coming and going beside the Wi-Fi changes the list,
            // not the way a session goes – that is no reason to break every session
            let signature = path.status == .satisfied
                ? "up " + (path.availableInterfaces.first.map { "\($0.type)-\($0.name)" } ?? "")
                : "down"
            let expensive = path.isExpensive
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.pathUpdated(signature, expensive: expensive)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "info.schmoldt.matgate.path"))
        self.monitor = monitor
    }

    private func pathUpdated(_ signature: String, expensive: Bool) {
        networkIsExpensive = expensive
        defer { pathSignature = signature }
        // the first answer is how things are, not a change; going down is no reason to start again (the attempts would fail) – coming up is
        guard let before = pathSignature, before != signature, signature != "down" else { return }
        networkChanged()
    }
}
