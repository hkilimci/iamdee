import Foundation

/// User preferences for restoring untitled drafts.
enum Settings {
    private enum Key {
        static let restoreDraftsAtLaunch = "restoreDraftsAtLaunch"
        static let reopenClosedDraftsFromDock = "reopenClosedDraftsFromDock"
        static let restoreDraftsWithSavedFile = "restoreDraftsWithSavedFile"
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.restoreDraftsAtLaunch: true,
            Key.reopenClosedDraftsFromDock: true,
            Key.restoreDraftsWithSavedFile: false,
        ])
    }

    static var restoreDraftsAtLaunch: Bool {
        get { UserDefaults.standard.bool(forKey: Key.restoreDraftsAtLaunch) }
        set { UserDefaults.standard.set(newValue, forKey: Key.restoreDraftsAtLaunch) }
    }

    static var reopenClosedDraftsFromDock: Bool {
        get { UserDefaults.standard.bool(forKey: Key.reopenClosedDraftsFromDock) }
        set { UserDefaults.standard.set(newValue, forKey: Key.reopenClosedDraftsFromDock) }
    }

    static var restoreDraftsWithSavedFile: Bool {
        get { UserDefaults.standard.bool(forKey: Key.restoreDraftsWithSavedFile) }
        set { UserDefaults.standard.set(newValue, forKey: Key.restoreDraftsWithSavedFile) }
    }
}
