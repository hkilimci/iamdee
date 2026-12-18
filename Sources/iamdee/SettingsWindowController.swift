import AppKit

/// The Settings window, with a switch for each automatic draft restoration behavior.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let restoreAtLaunch = NSSwitch(frame: .zero)
    private let reopenFromDock = NSSwitch(frame: .zero)
    private let restoreWithFile = NSSwitch(frame: .zero)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 176),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)

        let rows = [
            makeRow(
                title: "Restore drafts at launch",
                detail: "Open unsaved drafts when iamdee starts.",
                toggle: restoreAtLaunch,
                action: #selector(toggleRestoreAtLaunch(_:))
            ),
            makeRow(
                title: "Reopen drafts from the Dock",
                detail: "Restore closed drafts when iamdee has no open windows.",
                toggle: reopenFromDock,
                action: #selector(toggleReopenFromDock(_:))
            ),
            makeRow(
                title: "Restore drafts with a saved file",
                detail: "Also open unsaved drafts when iamdee starts from a saved file.",
                toggle: restoreWithFile,
                action: #selector(toggleRestoreWithFile(_:))
            ),
        ]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        for row in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        window.contentView = content
        sync()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        sync()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeRow(title: String, detail: String, toggle: NSSwitch, action: Selector) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13)
        let detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toggle.target = self
        toggle.action = action
        toggle.setAccessibilityLabel(title)
        toggle.translatesAutoresizingMaskIntoConstraints = false

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(labels)
        row.addSubview(toggle)
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            labels.topAnchor.constraint(equalTo: row.topAnchor),
            labels.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            toggle.leadingAnchor.constraint(greaterThanOrEqualTo: labels.trailingAnchor, constant: 16),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    private func sync() {
        restoreAtLaunch.state = Settings.restoreDraftsAtLaunch ? .on : .off
        reopenFromDock.state = Settings.reopenClosedDraftsFromDock ? .on : .off
        restoreWithFile.state = Settings.restoreDraftsWithSavedFile ? .on : .off
    }

    @objc private func toggleRestoreAtLaunch(_ sender: NSSwitch) {
        Settings.restoreDraftsAtLaunch = sender.state == .on
    }

    @objc private func toggleReopenFromDock(_ sender: NSSwitch) {
        Settings.reopenClosedDraftsFromDock = sender.state == .on
    }

    @objc private func toggleRestoreWithFile(_ sender: NSSwitch) {
        Settings.restoreDraftsWithSavedFile = sender.state == .on
    }
}
