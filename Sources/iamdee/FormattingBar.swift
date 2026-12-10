import AppKit

@MainActor
final class FormattingBar: NSView {
    private weak var editor: EditorWindowController?
    private let inlineCommands = MainMenu.inlineFormattingItems()
    private(set) var controls: [NSButton] = []
    private(set) var surfaces: [NSView] = []

    init(editor: EditorWindowController) {
        self.editor = editor
        super.init(frame: .zero)

        let style = popup("Text Style", title: "Style", items: MainMenu.textStyleItems())
        let inline = inlineCommands.enumerated().map { index, command in
            let button = NSButton(image: symbol(command.symbol, label: command.item.title),
                                  target: self, action: #selector(applyInlineFormat(_:)))
            button.tag = index
            prepare(button, label: command.item.title)
            button.widthAnchor.constraint(equalToConstant: 29).isActive = true
            return button
        }
        let lists = popup("Lists", icon: "list.bullet", items: MainMenu.listItems())
        let table = popup("Table", icon: "tablecells", items: MainMenu.tableItems())
        let insert = popup("Insert", title: "Insert", icon: "plus", items: MainMenu.blockItems())

        surfaces = [surface([style] + inline), surface([lists, table, insert])]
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
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func enableFormatting(_ enabled: Bool) {
        controls.forEach { $0.isEnabled = enabled }
    }

    private func popup(_ label: String, title: String = "", icon: String? = nil, items: [NSMenuItem]) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        let menu = NSMenu(title: label)
        let face = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let icon { face.image = symbol(icon, label: label) }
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
        controls.append(button)
    }

    private func symbol(_ name: String, label: String) -> NSImage {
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

    @objc private func applyInlineFormat(_ button: NSButton) {
        let command = inlineCommands[button.tag].item
        guard let editor, let action = command.action else { return }
        NSApp.sendAction(action, to: editor, from: command)
    }
}
