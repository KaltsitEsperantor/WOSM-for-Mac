import AppKit
import WOSMCore

/// Small modal error panel used for upload/revert authorization failures.
final class OsmUploadErrorController: NSWindowController {
    private let message: String

    init(message: String, title: String? = nil) {
        self.message = message
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title ?? L10n.t("Main.OsmUpload.Title")
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let label = NSTextField(wrappingLabelWithString: message)
        label.font = NSFont.systemFont(ofSize: 14)
        label.textColor = ThemeUI.error
        label.translatesAutoresizingMaskIntoConstraints = false
        let closeButton = NSButton.pushButton(L10n.t("Common.Close"), target: self, action: #selector(closePanel(_:)))
        closeButton.keyEquivalent = "\r"
        closeButton.keyEquivalentModifierMask = []
        root.addSubview(label)
        root.addSubview(closeButton)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            closeButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 18),
            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            closeButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
        ])
        window.defaultButtonCell = closeButton.cell as? NSButtonCell
    }

    @objc private func closePanel(_ sender: Any?) {
        if let window = window {
            if let parent = window.sheetParent { parent.endSheet(window) } else { window.orderOut(nil) }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        closePanel(nil)
    }
}
