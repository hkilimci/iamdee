import AppKit

// `iamdee --report-edit`, run by agents' tool hooks (see AgentEdits).
if CommandLine.arguments.dropFirst().first == "--report-edit" {
    AgentEdits.reportFromHook()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate: NSApplicationDelegate
    if let task = Headless.Task(Array(CommandLine.arguments.dropFirst())) {
        // Command-line checks that drive the real editor page without a window.
        app.setActivationPolicy(.prohibited)
        delegate = Headless(task)
    } else {
        delegate = AppDelegate()
    }
    app.delegate = delegate
    app.run()
}
