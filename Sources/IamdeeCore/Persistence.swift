import Foundation

/// When a document saves itself, when it rereads its file, and what its
/// save-status label says.
///
/// A pure state machine: the document feeds it events with the current time
/// and carries out the `Decision` it returns. It never touches a file, a
/// timer or a view itself, so every rule here can be tested by simulation.
public struct Persistence: Sendable {
    public struct Policy: Equatable, Sendable {
        /// Save once the user has paused this long...
        public var idle: TimeInterval = 1
        /// ...or once changes have waited this long, even while typing.
        public var maxWait: TimeInterval = 5
        /// How long "Saved" stays up after a save.
        public var savedVisible: TimeInterval = 2

        public init(idle: TimeInterval = 1, maxWait: TimeInterval = 5, savedVisible: TimeInterval = 2) {
            self.idle = idle
            self.maxWait = maxWait
            self.savedVisible = savedVisible
        }
    }

    public enum Event: Equatable, Sendable {
        /// Autosave applies only to documents with a file (not untitled ones).
        case autosaves(Bool)
        /// The content changed; `dirty` says whether it now differs from the file.
        case changed(dirty: Bool)
        /// A save began (an autosave, or one the user asked for).
        case saveStarted
        /// A save ended, with an error message if it failed.
        case saveFinished(error: String?)
        /// Something else may have written to the file.
        case diskChanged
        /// A check of the file asked for by a decision is done.
        case diskChecked
        /// A wake-up asked for by a decision.
        case tick
    }

    public struct Decision: Equatable, Sendable {
        /// Start saving now.
        public var save = false
        /// Read the file and merge in anything new.
        public var checkDisk = false
        /// Send `.tick` at this time (replacing any earlier request), or never.
        public var wake: TimeInterval?
        public var label: SaveLabel = .none

        public init(save: Bool = false, checkDisk: Bool = false, wake: TimeInterval? = nil, label: SaveLabel = .none) {
            self.save = save
            self.checkDisk = checkDisk
            self.wake = wake
            self.label = label
        }
    }

    public let policy: Policy
    private var autosaves = false
    private var dirty = false
    /// When the content last changed, and when the oldest unsaved change was made.
    private var lastChange: TimeInterval = 0
    private var firstUnsaved: TimeInterval?
    /// A save has been asked for but has not started yet.
    private var saveRequested = false
    private var saving = 0
    private var savedAt: TimeInterval?
    private var failure: Failure?
    private var checkingDisk = false
    /// The file changed while it could not be read safely (mid-save, mid-check).
    private var diskPending = false

    public init(policy: Policy = Policy()) {
        self.policy = policy
    }

    public mutating func handle(_ event: Event, at now: TimeInterval) -> Decision {
        var decision = Decision()
        switch event {
        case .autosaves(let enabled):
            autosaves = enabled
        case .changed(let isDirty):
            dirty = isDirty
            if isDirty {
                lastChange = now
                firstUnsaved = firstUnsaved ?? now
            } else {
                // Nothing left to save, so no failure left to report.
                firstUnsaved = nil
                failure = nil
            }
        case .saveStarted:
            saveRequested = false
            saving += 1
        case .saveFinished(let error):
            saving = max(saving - 1, 0)
            if let error {
                failure = Failure(message: error, at: now)
            } else {
                // Clean until the editor says otherwise: it reports right
                // after a save, including any edits made while it ran.
                failure = nil
                savedAt = now
                dirty = false
                firstUnsaved = nil
            }
        case .diskChanged:
            diskPending = true
        case .diskChecked:
            checkingDisk = false
        case .tick:
            break
        }

        let busy = saving > 0 || saveRequested || checkingDisk
        if diskPending && !busy {
            diskPending = false
            checkingDisk = true
            decision.checkDisk = true
        }
        if let due = saveDue, !busy {
            if now >= due {
                saveRequested = true
                decision.save = true
            } else {
                decision.wake = due
            }
        }
        decision.label = label(at: now)
        if decision.label == .saved, let savedAt {
            decision.wake = min(decision.wake ?? .infinity, savedAt + policy.savedVisible)
        }
        return decision
    }

    /// When the next autosave should happen, if one is needed.
    private var saveDue: TimeInterval? {
        guard autosaves, dirty, let firstUnsaved else { return nil }
        // After a failure, wait for another change rather than retry in a loop.
        if let failure, lastChange <= failure.at { return nil }
        return min(lastChange + policy.idle, firstUnsaved + policy.maxWait)
    }

    public func label(at now: TimeInterval) -> SaveLabel {
        guard autosaves else { return .none }
        if saving > 0 || saveRequested { return .saving }
        if let failure { return .failed(failure.message) }
        if dirty { return .saving }
        if let savedAt, now < savedAt + policy.savedVisible { return .saved }
        return .none
    }

    private struct Failure: Sendable {
        var message: String
        var at: TimeInterval
    }
}

/// What the window's save-status label shows.
public enum SaveLabel: Equatable, Sendable {
    case none
    case saving
    case saved
    case failed(String)

    public var text: String {
        switch self {
        case .none: ""
        case .saving: "Saving…"
        case .saved: "Saved"
        case .failed: "Not Saved"
        }
    }

    /// More detail, for a tooltip.
    public var detail: String? {
        if case .failed(let message) = self { message } else { nil }
    }
}
