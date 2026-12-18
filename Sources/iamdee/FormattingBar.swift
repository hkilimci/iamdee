import AppKit

@MainActor
final class FormattingBar: NSView {
    private weak var editor: EditorWindowController?
    private let commands: [(item: NSMenuItem, symbol: String)]
    private let findButton: NSButton
    let lockButton: NSButton
    let outlineButton: NSButton
    private var outlineSurface: NSView?
    private var outlineClearance: NSLayoutConstraint?
    private(set) var controls: [NSButton] = []
    private(set) var surfaces: [NSView] = []

    init(editor: EditorWindowController) {
        self.editor = editor
        let inlineCommands = MainMenu.inlineFormattingItems()
        commands = inlineCommands + MainMenu.blockFormattingItems()
        findButton = NSButton(image: Self.symbol("magnifyingglass", label: "Find"), target: editor,
                              action: #selector(EditorWindowController.showFindBar(_:)))
        lockButton = NSButton(image: Self.symbol("lock.open", label: "Lock Document"), target: editor,
                              action: #selector(EditorWindowController.toggleDocumentLock(_:)))
        outlineButton = NSButton(image: Self.symbol("sidebar.left", label: "Contents"), target: editor,
                                 action: #selector(EditorWindowController.toggleOutline(_:)))
        super.init(frame: .zero)

        prepare(findButton, label: "Find")
        findButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        prepare(lockButton, label: "Lock Document")
        lockButton.setButtonType(.pushOnPushOff)
        lockButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        prepare(outlineButton, label: "Show Contents")
        outlineButton.setButtonType(.pushOnPushOff)
        outlineButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let style = popup("Text Style", title: "Style", items: MainMenu.textStyleItems())
        let inline = formattingButtons(0..<inlineCommands.count, preferredWidth: 29)
        let blocks = formattingButtons(inlineCommands.count..<commands.count, preferredWidth: 27)
        let lists = popup("Lists", icon: "list.bullet", items: MainMenu.listItems())
        let table = popup("Table", icon: "tablecells", items: MainMenu.tableItems())

        let textControls = [lockButton, findButton, style] + inline
        let blockControls: [NSButton] = [lists, table] + blocks
        controls = textControls + blockControls
        surfaces = [surface(textControls), surface(blockControls)]
        let groups = NSStackView(views: surfaces)
        groups.spacing = 10
        groups.alignment = .centerY
        let content: NSView
        if #available(macOS 26, *) {
            let container = NSGlassEffectContainerView()
            container.spacing = 5
            container.contentView = groups
            content = container
        } else {
            content = groups
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        let sidebar = surface([outlineButton])
        self.outlineSurface = sidebar
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sidebar)
        outlineClearance = content.leadingAnchor.constraint(greaterThanOrEqualTo: sidebar.trailingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            sidebar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            sidebar.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        updateOutline(available: false, visible: false)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func enableFormatting(_ enabled: Bool) {
        for button in controls where button !== findButton && button !== lockButton { button.isEnabled = enabled }
    }

    func setLocked(_ locked: Bool) {
        lockButton.state = locked ? .on : .off
        let label = locked ? "Unlock Document (Read Only)" : "Lock Document"
        lockButton.image = Self.symbol(locked ? "lock.fill" : "lock.open", label: label)
        lockButton.toolTip = label
        lockButton.setAccessibilityLabel(label)
        lockButton.contentTintColor = locked ? .controlAccentColor : nil
    }

    func updateOutline(available: Bool, visible: Bool) {
        outlineSurface?.isHidden = !available
        outlineClearance?.isActive = available
        outlineButton.state = visible ? .on : .off
        outlineButton.contentTintColor = visible ? .controlAccentColor : nil
        let label = visible ? "Hide Contents" : "Show Contents"
        outlineButton.toolTip = label
        outlineButton.setAccessibilityLabel(label)
    }

    private func formattingButtons(_ indices: Range<Int>, preferredWidth: CGFloat) -> [NSButton] {
        indices.map { index in
            let command = commands[index]
            let button = NSButton(image: Self.symbol(command.symbol, label: command.item.title),
                                  target: self, action: #selector(applyFormat(_:)))
            button.tag = index
            prepare(button, label: command.item.title)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            let preferred = button.widthAnchor.constraint(equalToConstant: preferredWidth)
            preferred.priority = .defaultHigh
            preferred.isActive = true
            return button
        }
    }

    private func popup(_ label: String, title: String = "", icon: String? = nil, items: [NSMenuItem]) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        let menu = NSMenu(title: label)
        let face = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let icon { face.image = Self.symbol(icon, label: label) }
        menu.addItem(face)
        for item in items {
            item.target = editor
            menu.addItem(item)
        }
        button.menu = menu
        prepare(button, label: label)
        return button
    }

    private func prepare(_ button: NSButton, label: String) {
        button.isBordered = false
        button.controlSize = .small
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.heightAnchor.constraint(equalToConstant: 27).isActive = true
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private static func symbol(_ name: String, label: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        return image?.withSymbolConfiguration(configuration) ?? NSImage()
    }

    private func surface(_ buttons: [NSButton]) -> NSView {
        let row = NSStackView(views: buttons)
        row.spacing = 2
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 16.5
            glass.style = .regular
            if #available(macOS 27, *) { glass.effectIsInteractive = true }
            glass.contentView = row
            return glass
        }

        let background = NSVisualEffectView()
        background.material = .headerView
        background.blendingMode = .withinWindow
        background.wantsLayer = true
        background.layer?.cornerRadius = 16.5
        background.layer?.masksToBounds = true
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            row.topAnchor.constraint(equalTo: background.topAnchor),
            row.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        return background
    }

    @objc private func applyFormat(_ button: NSButton) {
        let command = commands[button.tag].item
        guard let editor, let action = command.action else { return }
        NSApp.sendAction(action, to: editor, from: command)
    }
}
