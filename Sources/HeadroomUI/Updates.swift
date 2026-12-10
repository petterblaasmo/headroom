import Foundation
import HeadroomCore
import Observation

/// What the menu knows about new versions of Headroom. The app fetches and installs them (see `Updater`);
/// this holds what there is to show and what the buttons do. There is none in a build made from source.
@MainActor @Observable
public final class Updates {
    public enum Waiting: Equatable, Sendable {
        /// Fetched and verified; a restart puts it in place.
        case downloaded(String)
        /// Found, but macOS wants a person's yes before it can be installed.
        case found(String)
    }

    /// Look for new versions once a day and install them without being asked.
    public var isAutomatic: Bool {
        didSet { if isAutomatic != oldValue { setAutomatic(isAutomatic) } }
    }
    public var waiting: Waiting?

    @ObservationIgnored private let setAutomatic: (Bool) -> Void
    /// Asks now, and answers in a window of its own.
    @ObservationIgnored public let check: () -> Void
    /// Puts the downloaded version in place and opens it.
    @ObservationIgnored public let restart: () -> Void

    public init(isAutomatic: Bool, setAutomatic: @escaping (Bool) -> Void, check: @escaping () -> Void, restart: @escaping () -> Void) {
        self.isAutomatic = isAutomatic
        self.setAutomatic = setAutomatic
        self.check = check
        self.restart = restart
    }
}

extension AppModel {
    /// How long the menu must have been closed before Headroom restarts by itself.
    static let quietBeforeRestart: TimeInterval = 10 * 60

    /// Whether a restart now would go unnoticed: the menu is closed and has been for a while, nothing is
    /// frozen, and nothing is being cleaned, scanned or asked. A slow Mac is left alone too.
    public func canRestart(at now: Date = Date()) -> Bool {
        guard !menuIsOpen, menuClosedAt.map({ now.timeIntervalSince($0) >= Self.quietBeforeRestart }) ?? true else { return false }
        return slowSince == nil && holds.isEmpty && paused.isEmpty && cleaning == nil && scanProgress == nil
            && !isAsking && !isAdvising && !isDiagnosing
    }

    func menuOpened() {
        menuIsOpen = true
    }

    func menuClosed(at now: Date = Date()) {
        menuIsOpen = false
        menuClosedAt = now
    }

    /// Writes an update into the day's record, the first time the new version runs.
    func noteUpdate() {
        guard isBundled, let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let previous = Self.versionBefore(version) else { return }
        reloadToday { $0.record(HistoryEvent(at: Date(), kind: .updated, subject: version, note: "was \(previous)")) }
    }

    /// The version that ran last, if it was another one. Remembers `version` for the next time.
    static func versionBefore(_ version: String, in defaults: UserDefaults = .standard) -> String? {
        let previous = defaults.string(forKey: "lastVersion")
        guard previous != version else { return nil }
        defaults.set(version, forKey: "lastVersion")
        return previous
    }
}
