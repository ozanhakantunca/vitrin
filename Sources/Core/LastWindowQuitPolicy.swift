// Vitrin — free & open-source window switcher for macOS (GPL-3.0-only)
//
// "Quit apps when their last window closes" (the Windows behaviour). This is the whole decision: the app
// layer feeds it the tracker's windows plus a few facts about the running apps, and quits the apps it
// returns with `NSRunningApplication.terminate()` (like ⌘Q, so unsaved-changes prompts still appear).

import CoreGraphics
import Foundation

/// Decides which apps to quit because the user closed their last standard window.
///
/// An app is quit only when all of these hold:
/// - the feature is on, the app is a regular (Dock) app with a bundle identifier, not Finder or Vitrin, not
///   terminated, and its exception does not say `keepRunningWhenLastWindowCloses`;
/// - it had at least one standard window, and now has no tracked window at all, and has had none for
///   `gracePeriod` (window → tab swaps, a welcome window replaced by the main window, re-reads after a
///   Space switch);
/// - it is not hidden (⌘H): the countdown starts over once the app is visible again;
/// - the caller's last look (`canQuit`) finds no window the tracker may have missed.
///
/// Only standard windows start the countdown: dialogs, open/save panels and windows that can't be minimized
/// (About, settings) have `isStandardWindow == false`. While one of those is open the app is not quit,
/// though; the countdown starts when it closes. Floating panels and sheets never reach the tracker. Once a
/// window was seen as standard it keeps counting until it closes, because minimized windows and windows of
/// hidden apps briefly report a dialog subrole.
public struct LastWindowQuitPolicy: Sendable, Equatable {
    /// How long an app must stay without standard windows before it is quit.
    /// Long enough for an app that closes a welcome window before its main window is up (an IDE opening a
    /// project).
    public static let gracePeriod: TimeInterval = 3
    /// Apps that are never quit, whatever the settings say.
    public static let alwaysKeptBundleIdentifiers: Set<String> = [
        "com.apple.finder",
        "io.github.ozanhakantunca.vitrin",
    ]
    /// More apps than this losing their last window within `simultaneityWindow` of each other looks like a
    /// tracking glitch (sleep/wake, a permission change), not something the user did: none of them is quit.
    public static let maximumSimultaneousQuits = 2
    /// How close together countdowns must start to count as "at the same moment". Apps are scanned one by
    /// one, so a glitch empties them milliseconds apart rather than in one update.
    public static let simultaneityWindow: TimeInterval = 2

    /// What the policy needs to know about one running app.
    public struct RunningApp: Sendable, Equatable {
        public var pid: pid_t
        public var bundleIdentifier: String?
        /// `NSApplication.ActivationPolicy.regular`: the app shows in the Dock.
        public var isRegular: Bool
        public var isHidden: Bool
        public var isTerminated: Bool

        public init(pid: pid_t, bundleIdentifier: String?, isRegular: Bool = true, isHidden: Bool = false,
                    isTerminated: Bool = false) {
            self.pid = pid
            self.bundleIdentifier = bundleIdentifier
            self.isRegular = isRegular
            self.isHidden = isHidden
            self.isTerminated = isTerminated
        }
    }

    public struct Outcome: Sendable, Equatable {
        /// Apps to quit now.
        public var appsToQuit: [pid_t]
        /// When to call `update` again even if nothing changes (an app is counting down), as `now` time.
        public var nextCheck: TimeInterval?

        public init(appsToQuit: [pid_t] = [], nextCheck: TimeInterval? = nil) {
            self.appsToQuit = appsToQuit
            self.nextCheck = nextCheck
        }
    }

    struct AppState: Sendable, Equatable {
        /// Open windows of the app that are (or were once seen as) standard windows.
        var standardWindowIDs: Set<CGWindowID> = []
        /// The app had a standard window since it started being watched (or since it was last quit).
        var hadStandardWindow = false
        /// When the app's window count reached zero while visible.
        var zeroSince: TimeInterval?
        /// `zeroSince` of the current or last countdown, kept after the quit was sent (for the glitch guard).
        var countdownStart: TimeInterval?
        /// A quit was already sent; don't send another until the app shows a window again.
        var quitRequested = false
    }

    private(set) var apps: [pid_t: AppState] = [:]

    public init() {}

    /// Apps whose state is kept (pass their facts to the next `update`, even if they have no windows).
    public var watchedPIDs: Set<pid_t> { Set(apps.keys) }

    /// Forgets everything (tracking stopped, or its windows can't be trusted).
    public mutating func reset() {
        apps.removeAll()
    }

    /// Whether `app` may ever be quit by this feature.
    public static func isEligible(_ app: RunningApp, settings: AppSettings, ownPID: pid_t) -> Bool {
        guard settings.quitAppsWhenLastWindowCloses, app.isRegular, !app.isTerminated,
              app.pid > 0, app.pid != ownPID else { return false }
        // Exceptions are keyed by bundle identifier: a process without one (a Python or Java GUI) could never
        // be given "Keep running", so it is left alone.
        guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return false }
        if alwaysKeptBundleIdentifiers.contains(bundleID) { return false }
        return settings.exception(forBundleIdentifier: bundleID)?.keepRunningWhenLastWindowCloses != true
    }

    /// Feeds the current windows (all apps) and the facts of the apps in `runningApps`; returns the apps to
    /// quit now. Apps missing from `runningApps` are forgotten. `now` is a monotonic time in seconds.
    ///
    /// `canQuit` is asked once for each app about to be quit: a last look for a window `windows` doesn't
    /// have (one on another Space the tracker couldn't read, or one that opened a moment ago). An app it
    /// refuses is not quit until it has shown a standard window again.
    public mutating func update(windows: [WindowInfo], runningApps: [RunningApp], settings: AppSettings,
                                ownPID: pid_t, now: TimeInterval,
                                canQuit: (pid_t) -> Bool = { _ in true }) -> Outcome {
        guard settings.quitAppsWhenLastWindowCloses else {
            reset()
            return Outcome()
        }
        let windowsByPID = Dictionary(grouping: windows, by: \.pid)
        var next: [pid_t: AppState] = [:]
        var ready: [pid_t] = []
        var nextCheck: TimeInterval?

        for app in runningApps where next[app.pid] == nil {
            guard Self.isEligible(app, settings: settings, ownPID: ownPID) else { continue }
            var state = apps[app.pid] ?? AppState()
            let present = windowsByPID[app.pid] ?? []
            let standardNow = present.filter { $0.isStandardWindow || $0.isMinimized || $0.isFullscreen }.map(\.id)
            state.standardWindowIDs = state.standardWindowIDs.intersection(present.map(\.id)).union(standardNow)

            if !state.standardWindowIDs.isEmpty {
                state.hadStandardWindow = true
                state.zeroSince = nil
                state.countdownStart = nil
                state.quitRequested = false
            } else if state.hadStandardWindow && !state.quitRequested {
                if app.isHidden || !present.isEmpty {
                    // Hidden, or a dialog / settings window is still open: no countdown until that ends.
                    state.zeroSince = nil
                    state.countdownStart = nil
                } else {
                    let since = state.zeroSince ?? now
                    state.zeroSince = since
                    state.countdownStart = since
                    let deadline = since + Self.gracePeriod
                    if now >= deadline {
                        ready.append(app.pid)
                    } else {
                        nextCheck = min(nextCheck ?? deadline, deadline)
                    }
                }
            }
            next[app.pid] = state
        }

        // Glitch guard: too many countdowns that started close together, counting the apps still waiting
        // and those quit a moment ago. Forget that they had windows: they are quit only after showing a
        // window again.
        var glitched: Set<pid_t> = []
        for pid in ready {
            guard let start = next[pid]?.countdownStart else { continue }
            let cluster = next.filter { _, state in
                state.countdownStart.map { abs($0 - start) <= Self.simultaneityWindow } ?? false
            }
            if cluster.count > Self.maximumSimultaneousQuits { glitched.formUnion(cluster.keys) }
        }
        for pid in glitched where next[pid]?.quitRequested != true { next[pid] = AppState() }
        ready.removeAll(where: glitched.contains)

        ready = ready.filter { pid in
            if canQuit(pid) { return true }
            next[pid] = AppState()
            return false
        }
        for pid in ready {
            next[pid]?.quitRequested = true
            next[pid]?.zeroSince = nil
        }
        if !glitched.isEmpty {
            // The forgotten apps' deadlines no longer need a wake-up.
            nextCheck = next.values.compactMap { $0.zeroSince.map { $0 + Self.gracePeriod } }.min()
        }
        apps = next
        return Outcome(appsToQuit: ready.sorted(), nextCheck: nextCheck)
    }
}
