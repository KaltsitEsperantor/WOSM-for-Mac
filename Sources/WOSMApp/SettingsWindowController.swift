import AppKit
import WOSMCore

/// Sections of the settings window (opened from different entry points, like the original).
enum SettingsSection {
    case appearance
    case data
    case gpsPoints
    case sources
}

/// Settings sheet mirroring the original four-tab `SettingsWindow` (860×660, min 740×560):
/// Appearance (theme + language), Data (projections, alignment, tile storage, backup),
/// GPS points and Tile sources. All edits apply to a clone; Save validates every tab first.
final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onApply: ((AppSettings) -> Void)?
    var onCancel: (() -> Void)?

    private var working: AppSettings
    private let initialSection: SettingsSection
    private let tabBar = NSStackView()
    private let tabContentContainer = ThemedView()
    private var tabButtons: [SettingsSection: NSButton] = [:]
    private var tabContentViews: [SettingsSection: NSView] = [:]
    private let tabOrder: [SettingsSection] = [.appearance, .data, .gpsPoints, .sources]
    private var selectedSection: SettingsSection = .appearance

    // MARK: Appearance

    private let themePopup = NSPopUpButton()
    private let themeMetadataLabel = NSTextField(wrappingLabelWithString: "")
    private let themeDescriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let themeErrorsLabel = NSTextField(wrappingLabelWithString: "")
    private let removeThemeButton = NSButton()
    private let languagePopup = NSPopUpButton()
    private let previewCard = ThemedView()
    private let previewTitleLabel = NSTextField.label("WOSM", size: 20, color: ThemeUI.text, weight: .semibold)
    private let previewSubtitleLabel = NSTextField.label("OpenStreetMap Editor", size: 12, color: ThemeUI.mutedText)
    private let previewPrimaryButton = NSButton()
    private let previewSecondaryButton = NSButton()
    private var themeItems: [ThemeDefinition] = []
    private var themeEditorController: ThemeEditorWindowController?
    private var importPanel: NSOpenPanel?

    // MARK: Data

    private let importProjectionPopup = NSPopUpButton()
    private let customImportWktTextView = NSTextView()
    private var customImportWktScroll: NSScrollView!
    private let displayAlignmentPopup = NSPopUpButton()
    private let displayOffsetXField = NSTextField()
    private let displayOffsetYField = NSTextField()
    private let customDisplayWktTextView = NSTextView()
    private var customDisplayWktScroll: NSScrollView!
    private let tilePerformancePopup = NSPopUpButton()
    private let tileCacheDaysField = NSTextField()
    private let autosaveEnabledCheckbox = NSButton()
    private let autosaveIntervalField = NSTextField()
    private let autosaveFilesField = NSTextField()
    private let keepBackupCheckbox = NSButton()
    private let notifyOnSaveCheckbox = NSButton()
    private let debugModeCheckbox = NSButton()

    // MARK: GPS points

    private let gpsDrawLinesCheckbox = NSButton()
    private let gpsLineDistanceField = NSTextField()
    private let gpsLargePointsCheckbox = NSButton()
    private let gpsTrackWidthField = NSTextField()
    private var gpsColorRadioButtons: [NSButton] = []
    private let gpsSpeedProfilePopup = NSPopUpButton()
    private let gpsHeatmapBlendPopup = NSPopUpButton()
    private let gpsHeatmapSlider = NSSlider()
    private let gpsHeatmapValueLabel = NSTextField.label("0", size: 11, color: ThemeUI.mutedText)
    private let gpsHeatmapTargetColorCheckbox = NSButton()
    private var selectedGpsColorMode: GpsTrackColorMode = .singleColor

    // MARK: Sources

    private let sourcesTable = NSTableView()
    private var sourcesScroll: NSScrollView!
    private let sourceNameField = NSTextField()
    private let sourceUrlTextView = NSTextView()
    private let sourceMapZoomField = NSTextField()
    private let sourceImageZoomField = NSTextField()
    private let sourceTokenField = NSSecureTextField()
    private let sourceAttributionField = NSTextField()
    private let sourceAttributionUrlField = NSTextField()
    private let sourceEtagsTextView = NSTextView()
    private let sourceMd5sTextView = NSTextView()
    private let sourceVisibleCheckbox = NSButton()
    private let sourceKnownCheckbox = NSButton()
    private let sourceSmoothZoomCheckbox = NSButton()
    private var selectedSourceIndex: Int?
    private var isSyncingSources = false

    private let labelColumnWidth: CGFloat = 130

    init(settings: AppSettings, section: SettingsSection = .appearance) {
        working = settings.clone()
        AppSettingsService.ensureDefaults(working)
        initialSection = section
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("Settings.Title")
        window.minSize = NSSize(width: 740, height: 560)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        populate()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Layout helpers

    private func makeTabView() -> (view: ThemedView, scroll: NSScrollView, stack: NSStackView) {
        let view = ThemedView()
        view.background = ThemeUI.window
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let document = FlippedContainerView()
        document.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -14),
        ])
        return (view, scroll, stack)
    }

    private func addFullWidth(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func heading(_ text: String, size: CGFloat = 16, to stack: NSStackView) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: size, weight: .semibold)
        label.textColor = ThemeUI.text
        addFullWidth(label, to: stack)
        stack.setCustomSpacing(10, after: label)
    }

    private func helpLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = ThemeUI.mutedText
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A label + control row with a fixed-width label column.
    private func formRow(_ labelText: String, _ content: NSView, labelWidth: CGFloat? = nil, topAligned: Bool = false) -> NSView {
        let width = labelWidth ?? labelColumnWidth
        let label = NSTextField(wrappingLabelWithString: labelText)
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = ThemeUI.text
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        content.translatesAutoresizingMaskIntoConstraints = false
        let row = NSStackView(views: [label, content])
        row.orientation = .horizontal
        row.alignment = topAligned ? .top : .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    /// A help paragraph aligned with the control column of `formRow` (label width + spacing).
    private func helpRow(_ text: String, labelWidth: CGFloat? = nil) -> NSView {
        let width = labelWidth ?? labelColumnWidth
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: width + 8).isActive = true
        let label = helpLabel(text)
        let row = NSStackView(views: [spacer, label])
        row.orientation = .horizontal
        row.alignment = .top
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func indented(_ view: NSView, by amount: CGFloat) -> NSView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: amount).isActive = true
        let row = NSStackView(views: [spacer, view])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func separatorView() -> NSView {
        let line = ThemedView()
        line.background = ThemeUI.border
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func configureTextField(_ field: NSTextField, width: CGFloat? = nil, placeholder: String? = nil) {
        field.translatesAutoresizingMaskIntoConstraints = false
        field.font = NSFont.systemFont(ofSize: 12)
        field.placeholderString = placeholder
        if let width = width {
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            field.setContentHuggingPriority(.required, for: .horizontal)
        } else {
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
    }

    private func makeTextScroll(_ textView: NSTextView, height: CGFloat, monospaced: Bool = false) -> NSScrollView {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.allowsUndo = true
        textView.drawsBackground = true
        textView.backgroundColor = ThemeUI.surface
        textView.textColor = ThemeUI.text
        textView.insertionPointColor = ThemeUI.text
        textView.font = monospaced ? (NSFont(name: "Menlo", size: 11) ?? NSFont.systemFont(ofSize: 11)) : NSFont.systemFont(ofSize: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = ThemeUI.surface
        scroll.documentView = textView
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return scroll
    }

    private func makeButton(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    private func configurePopup(_ popup: NSPopUpButton, width: CGFloat? = nil) {
        popup.translatesAutoresizingMaskIntoConstraints = false
        popup.font = NSFont.systemFont(ofSize: 12)
        if let width = width {
            popup.widthAnchor.constraint(equalToConstant: width).isActive = true
            popup.setContentHuggingPriority(.required, for: .horizontal)
        } else {
            popup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
    }

    // MARK: - Window construction

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        // Custom themed tab bar (the system NSTabView tab strip does not follow the WOSM palette on macOS 26).
        tabBar.orientation = .horizontal
        tabBar.alignment = .centerY
        tabBar.spacing = 6
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(tabBar)
        let tabTitles: [(SettingsSection, String)] = [
            (.appearance, L10n.t("Settings.Appearance")),
            (.data, L10n.t("Settings.Data")),
            (.gpsPoints, L10n.t("Settings.GpsPoints")),
            (.sources, L10n.t("Settings.Sources")),
        ]
        for (index, entry) in tabTitles.enumerated() {
            let button = NSButton(title: entry.1, target: self, action: #selector(tabButtonClicked(_:)))
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 4
            button.tag = index
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            tabButtons[entry.0] = button
            tabBar.addArrangedSubview(button)
        }

        tabContentContainer.background = ThemeUI.window
        tabContentContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(tabContentContainer)
        let contentViews: [(SettingsSection, NSView)] = [
            (.appearance, buildAppearanceTab()),
            (.data, buildDataTab()),
            (.gpsPoints, buildGpsTab()),
            (.sources, buildSourcesTab()),
        ]
        for (section, content) in contentViews {
            tabContentViews[section] = content
            content.translatesAutoresizingMaskIntoConstraints = false
            tabContentContainer.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: tabContentContainer.topAnchor),
                content.leadingAnchor.constraint(equalTo: tabContentContainer.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: tabContentContainer.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: tabContentContainer.bottomAnchor),
            ])
            content.isHidden = section != initialSection
        }
        selectedSection = initialSection
        applyTabStyles()

        let backButton = makeButton(L10n.t("Settings.Back"), action: #selector(backClicked(_:)))
        backButton.keyEquivalent = "\u{1b}"
        backButton.widthAnchor.constraint(equalToConstant: 88).isActive = true
        let saveButton = makeButton(L10n.t("Common.Save"), action: #selector(saveClicked(_:)))
        saveButton.keyEquivalent = "\r"
        saveButton.widthAnchor.constraint(equalToConstant: 88).isActive = true
        let buttonRow = NSStackView(views: [backButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            tabContentContainer.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 8),
            tabContentContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            tabContentContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            tabContentContainer.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -8),
            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
    }

    @objc private func tabButtonClicked(_ sender: NSButton) {
        guard tabOrder.indices.contains(sender.tag) else { return }
        selectTab(tabOrder[sender.tag])
    }

    private func applyTabStyles() {
        for section in tabOrder {
            guard let button = tabButtons[section] else { continue }
            let selected = section == selectedSection
            button.layer?.backgroundColor = selected ? ThemeUI.selection.cgColor : NSColor.clear.cgColor
            let color = selected ? ThemeUI.selectionText : ThemeUI.mutedText
            button.attributedTitle = NSAttributedString(
                string: button.title,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular),
                    .foregroundColor: color,
                ])
        }
    }

    private func selectTab(_ section: SettingsSection) {
        selectedSection = section
        for (candidate, view) in tabContentViews {
            view.isHidden = candidate != section
        }
        applyTabStyles()
    }

    // MARK: Appearance tab

    private func buildAppearanceTab() -> NSView {
        let (view, _, stack) = makeTabView()
        let themeHeading = NSTextField(wrappingLabelWithString: L10n.t("Settings.Theme"))
        themeHeading.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        themeHeading.textColor = ThemeUI.text
        addFullWidth(themeHeading, to: stack)
        stack.setCustomSpacing(14, after: themeHeading)

        configurePopup(themePopup, width: 390)
        themePopup.target = self
        themePopup.action = #selector(themeSelectionChanged(_:))
        addFullWidth(formRow(L10n.t("Settings.InterfaceTheme"), themePopup), to: stack)

        let newButton = makeButton(L10n.t("Settings.NewTheme"), action: #selector(newThemeClicked(_:)))
        let editButton = makeButton(L10n.t("Settings.EditTheme"), action: #selector(editThemeClicked(_:)))
        let importButton = makeButton(L10n.t("Settings.ImportTheme"), action: #selector(importThemeClicked(_:)))
        removeThemeButton.title = L10n.t("Settings.RemoveTheme")
        removeThemeButton.bezelStyle = .rounded
        removeThemeButton.target = self
        removeThemeButton.action = #selector(removeThemeClicked(_:))
        removeThemeButton.translatesAutoresizingMaskIntoConstraints = false
        let actionsRow = NSStackView(views: [newButton, editButton, importButton, removeThemeButton])
        actionsRow.orientation = .horizontal
        actionsRow.spacing = 8
        actionsRow.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(indented(actionsRow, by: labelColumnWidth + 8), to: stack)

        themeMetadataLabel.font = NSFont.systemFont(ofSize: 11)
        themeMetadataLabel.textColor = ThemeUI.mutedText
        addFullWidth(indented(themeMetadataLabel, by: labelColumnWidth + 8), to: stack)

        themeDescriptionLabel.font = NSFont.systemFont(ofSize: 12)
        themeDescriptionLabel.textColor = ThemeUI.text
        addFullWidth(indented(themeDescriptionLabel, by: labelColumnWidth + 8), to: stack)

        configurePopup(languagePopup, width: 390)
        addFullWidth(formRow(L10n.t("Settings.InterfaceLanguage"), languagePopup), to: stack)

        themeErrorsLabel.font = NSFont.systemFont(ofSize: 11)
        themeErrorsLabel.textColor = ThemeUI.mutedText
        themeErrorsLabel.isHidden = true
        addFullWidth(indented(themeErrorsLabel, by: labelColumnWidth + 8), to: stack)

        buildPreviewCard()
        addFullWidth(previewCard, to: stack)
        return view
    }

    private func buildPreviewCard() {
        previewCard.background = ThemeUI.window
        previewCard.drawsBorder = true
        previewCard.cornerRadius = 2
        previewCard.translatesAutoresizingMaskIntoConstraints = false
        previewTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        previewSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        previewPrimaryButton.isBordered = false
        previewPrimaryButton.wantsLayer = true
        previewPrimaryButton.layer?.cornerRadius = 2
        previewPrimaryButton.translatesAutoresizingMaskIntoConstraints = false
        previewPrimaryButton.title = L10n.t("Settings.PreviewPrimaryAction")
        previewPrimaryButton.setAccessibilityLabel(L10n.t("Settings.PreviewPrimaryAction"))
        previewSecondaryButton.isBordered = true
        previewSecondaryButton.bezelStyle = .rounded
        previewSecondaryButton.isEnabled = false
        previewSecondaryButton.translatesAutoresizingMaskIntoConstraints = false
        previewSecondaryButton.title = L10n.t("Settings.PreviewSecondaryAction")
        let buttonRow = NSStackView(views: [previewPrimaryButton, previewSecondaryButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        for subview in [previewTitleLabel, previewSubtitleLabel, buttonRow] { previewCard.addSubview(subview) }
        NSLayoutConstraint.activate([
            previewTitleLabel.topAnchor.constraint(equalTo: previewCard.topAnchor, constant: 16),
            previewTitleLabel.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor, constant: 16),
            previewSubtitleLabel.topAnchor.constraint(equalTo: previewTitleLabel.bottomAnchor, constant: 3),
            previewSubtitleLabel.leadingAnchor.constraint(equalTo: previewTitleLabel.leadingAnchor),
            buttonRow.topAnchor.constraint(equalTo: previewSubtitleLabel.bottomAnchor, constant: 14),
            buttonRow.leadingAnchor.constraint(equalTo: previewTitleLabel.leadingAnchor),
            buttonRow.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor, constant: -16),
            previewPrimaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            previewPrimaryButton.heightAnchor.constraint(equalToConstant: 24),
            previewSecondaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
        ])
    }

    private func updateThemeDetails() {
        guard let theme = selectedTheme else { return }
        themeMetadataLabel.stringValue = theme.isBuiltIn
            ? OSMMessageFormat.format(L10n.t("Settings.BuiltInThemeMetadata"), [theme.version])
            : OSMMessageFormat.format(L10n.t("Settings.ThemeMetadata"), [theme.author, theme.version])
        themeDescriptionLabel.stringValue = theme.description
        themeDescriptionLabel.isHidden = theme.description.isEmpty
        removeThemeButton.isEnabled = !theme.isBuiltIn
        let previewPalette = theme.id.caseInsensitiveCompare(ThemeService.systemThemeId) == .orderedSame
            ? ThemeService.shared.palette
            : theme.palette
        applyPreviewPalette(previewPalette)
    }

    private func applyPreviewPalette(_ palette: ThemePalette) {
        previewCard.background = palette.window.nsColor
        previewCard.needsDisplay = true
        previewTitleLabel.textColor = palette.text.nsColor
        previewSubtitleLabel.textColor = palette.mutedText.nsColor
        previewPrimaryButton.layer?.backgroundColor = palette.accent.nsColor.cgColor
        previewPrimaryButton.attributedTitle = NSAttributedString(
            string: L10n.t("Settings.PreviewPrimaryAction"),
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: palette.accentText.nsColor])
        previewSecondaryButton.attributedTitle = NSAttributedString(
            string: L10n.t("Settings.PreviewSecondaryAction"),
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: palette.text.nsColor])
    }

    private var selectedTheme: ThemeDefinition? {
        let index = themePopup.indexOfSelectedItem
        guard index >= 0, themeItems.indices.contains(index) else { return nil }
        return themeItems[index]
    }

    private func reloadThemes(selecting themeId: String) {
        ThemeService.shared.reloadCatalog()
        themeItems = ThemeService.shared.themes
        themePopup.removeAllItems()
        for theme in themeItems {
            let title = theme.author.isEmpty
                ? theme.name
                : "\(theme.name) — \(L10n.t("Settings.AuthorLabel"))\(theme.author)"
            themePopup.addItem(withTitle: title)
            let item = themePopup.lastItem
            item?.representedObject = theme.id
            if let path = theme.iconPath, let image = NSImage(contentsOfFile: path) {
                image.size = NSSize(width: 24, height: 24)
                item?.image = image
            }
        }
        var index = themeItems.firstIndex { $0.id.caseInsensitiveCompare(themeId) == .orderedSame }
        if index == nil { index = themeItems.firstIndex { $0.id.caseInsensitiveCompare(ThemeService.systemThemeId) == .orderedSame } }
        themePopup.selectItem(at: index ?? 0)
        updateThemeDetails()
    }

    private func resolvedThemeForEditing(_ theme: ThemeDefinition) -> ThemeDefinition {
        if theme.id.caseInsensitiveCompare(ThemeService.systemThemeId) != .orderedSame { return theme }
        let effectiveId = ThemeService.shared.effectiveThemeId
        return ThemeService.shared.theme(withId: effectiveId) ?? theme
    }

    private func presentThemeEditor(source: ThemeDefinition?, existing: ThemeDefinition?, defaultName: String) {
        guard themeEditorController == nil, let window = window else { return }
        let editor = ThemeEditorWindowController(source: source, existing: existing, defaultName: defaultName)
        guard let sheet = editor.window else { return }
        themeEditorController = editor
        window.beginSheet(sheet) { [weak self, weak editor] response in
            let saved = editor?.savedTheme
            self?.themeEditorController = nil
            if response == .OK, let saved = saved {
                self?.reloadThemes(selecting: saved.id)
            }
        }
    }

    @objc private func themeSelectionChanged(_ sender: Any?) {
        updateThemeDetails()
    }

    @objc private func newThemeClicked(_ sender: Any?) {
        guard let selected = selectedTheme else { return }
        let source = resolvedThemeForEditing(selected)
        presentThemeEditor(source: source, existing: nil, defaultName: L10n.t("Settings.NewThemeName"))
    }

    @objc private func editThemeClicked(_ sender: Any?) {
        guard let selected = selectedTheme else { return }
        let source = resolvedThemeForEditing(selected)
        if selected.isBuiltIn {
            let copyName = OSMMessageFormat.format(L10n.t("Settings.ThemeCopyName"), [source.name])
            presentThemeEditor(source: source, existing: nil, defaultName: copyName)
        } else {
            presentThemeEditor(source: source, existing: selected, defaultName: source.name)
        }
    }

    @objc private func importThemeClicked(_ sender: Any?) {
        guard importPanel == nil, let window = window else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.t("Settings.ImportThemeDialogTitle")
        panel.allowedFileTypes = ["wosm-theme", "zip"]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        importPanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            let url = panel.url
            self?.importPanel = nil
            guard let self = self, response == .OK, let url = url else { return }
            do {
                let installed = try ThemeService.shared.importTheme(from: url)
                self.reloadThemes(selecting: installed.id)
            } catch {
                Alerts.showError(on: self.window, title: L10n.t("Settings.ImportThemeErrorTitle"), message: error.localizedDescription)
            }
        }
    }

    @objc private func removeThemeClicked(_ sender: Any?) {
        guard let theme = selectedTheme, !theme.isBuiltIn, let window = window else { return }
        let message = OSMMessageFormat.format(L10n.t("Settings.DeleteThemeConfirm"), [theme.name])
        Alerts.confirm(on: window, title: L10n.t("Settings.DeleteThemeTitle"), message: message, confirmTitle: L10n.t("Common.Delete"), destructive: true) { [weak self] confirmed in
            guard let self = self, confirmed else { return }
            do {
                try ThemeService.shared.deleteTheme(theme)
                self.reloadThemes(selecting: ThemeService.systemThemeId)
            } catch {
                Alerts.showError(on: self.window, title: L10n.t("Settings.DeleteThemeErrorTitle"), message: error.localizedDescription)
            }
        }
    }

    // MARK: Data tab

    private func buildDataTab() -> NSView {
        let (view, _, stack) = makeTabView()

        heading(L10n.t("Settings.ImportProjection"), to: stack)
        configurePopup(importProjectionPopup, width: 390)
        importProjectionPopup.target = self
        importProjectionPopup.action = #selector(projectionSelectionChanged(_:))
        addFullWidth(formRow(L10n.t("Settings.DefaultImportProjection"), importProjectionPopup), to: stack)
        customImportWktScroll = makeTextScroll(customImportWktTextView, height: 120, monospaced: true)
        addFullWidth(formRow(L10n.t("Settings.CustomProjectionWkt"), customImportWktScroll, topAligned: true), to: stack)
        addFullWidth(helpRow(L10n.t("Settings.ImportProjectionHelp")), to: stack)
        stack.setCustomSpacing(18, after: stack.arrangedSubviews.last!)

        heading(L10n.t("Settings.DisplayAlignment"), to: stack)
        configurePopup(displayAlignmentPopup, width: 390)
        displayAlignmentPopup.target = self
        displayAlignmentPopup.action = #selector(projectionSelectionChanged(_:))
        addFullWidth(formRow(L10n.t("Settings.DisplayAlignmentProjection"), displayAlignmentPopup), to: stack)
        configureTextField(displayOffsetXField, width: 110)
        configureTextField(displayOffsetYField, width: 110)
        let offsetRow = NSStackView(views: [displayOffsetXField, displayOffsetYField])
        offsetRow.orientation = .horizontal
        offsetRow.spacing = 8
        offsetRow.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(formRow(L10n.t("Settings.DisplayAlignmentOffset"), offsetRow), to: stack)
        customDisplayWktScroll = makeTextScroll(customDisplayWktTextView, height: 90, monospaced: true)
        addFullWidth(formRow(L10n.t("Settings.CustomProjectionWkt"), customDisplayWktScroll, topAligned: true), to: stack)
        addFullWidth(helpRow(L10n.t("Settings.DisplayAlignmentHelp")), to: stack)
        stack.setCustomSpacing(18, after: stack.arrangedSubviews.last!)

        heading(L10n.t("Settings.TileStoragePerformance"), to: stack)
        configurePopup(tilePerformancePopup, width: 390)
        addFullWidth(formRow(L10n.t("Settings.TilePerformanceMode"), tilePerformancePopup), to: stack)
        configureTextField(tileCacheDaysField, width: 80)
        addFullWidth(formRow(L10n.t("Settings.TileCacheDays"), tileCacheDaysField), to: stack)
        addFullWidth(helpRow(L10n.t("Settings.TileStorageHelp")), to: stack)
        stack.setCustomSpacing(18, after: stack.arrangedSubviews.last!)

        heading(L10n.t("Settings.FileBackup"), to: stack)
        configureCheckbox(autosaveEnabledCheckbox, title: L10n.t("Settings.EnableAutosave"))
        addFullWidth(indented(autosaveEnabledCheckbox, by: labelColumnWidth + 8), to: stack)
        configureTextField(autosaveIntervalField, width: 80)
        addFullWidth(formRow(L10n.t("Settings.AutosaveIntervalSeconds"), autosaveIntervalField), to: stack)
        configureTextField(autosaveFilesField, width: 80)
        addFullWidth(formRow(L10n.t("Settings.AutosaveFilesPerLayer"), autosaveFilesField), to: stack)
        addFullWidth(helpRow(L10n.t("Settings.AutosaveHelp")), to: stack)
        addFullWidth(separatorView(), to: stack)
        configureCheckbox(keepBackupCheckbox, title: L10n.t("Settings.KeepBackupFileOnSave"))
        addFullWidth(indented(keepBackupCheckbox, by: labelColumnWidth + 8), to: stack)
        addFullWidth(helpRow(L10n.t("Settings.KeepBackupHelp")), to: stack)
        addFullWidth(separatorView(), to: stack)
        configureCheckbox(notifyOnSaveCheckbox, title: L10n.t("Settings.NotifyOnEverySave"))
        addFullWidth(indented(notifyOnSaveCheckbox, by: labelColumnWidth + 8), to: stack)
        addFullWidth(separatorView(), to: stack)
        configureCheckbox(debugModeCheckbox, title: L10n.t("Settings.DebugMode"))
        addFullWidth(indented(debugModeCheckbox, by: labelColumnWidth + 8), to: stack)
        addFullWidth(helpRow(L10n.t("Settings.DebugModeHelp")), to: stack)
        return view
    }

    private func configureCheckbox(_ checkbox: NSButton, title: String) {
        checkbox.setButtonType(.switch)
        checkbox.title = title
        checkbox.font = NSFont.systemFont(ofSize: 12)
        checkbox.translatesAutoresizingMaskIntoConstraints = false
    }

    // MARK: GPS points tab

    private func buildGpsTab() -> NSView {
        let (view, _, stack) = makeTabView()
        let gpsLabelWidth: CGFloat = 180

        let titleLabel = NSTextField.label(L10n.t("Settings.GpsPoints"), size: 16, color: ThemeUI.text, weight: .semibold)
        let descriptionLabel = NSTextField(wrappingLabelWithString: L10n.t("Settings.GpsPointsDescription"))
        descriptionLabel.font = NSFont.systemFont(ofSize: 11)
        descriptionLabel.textColor = ThemeUI.mutedText
        descriptionLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = LucideIcon.image("map-pin", size: 48)
        if #available(macOS 10.14, *) { iconView.contentTintColor = ThemeUI.accent }
        iconView.widthAnchor.constraint(equalToConstant: 48).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let titleStack = NSStackView(views: [titleLabel, descriptionLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 3
        let headerRow = NSStackView(views: [titleStack, NSView(), iconView])
        headerRow.orientation = .horizontal
        headerRow.alignment = .top
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(headerRow, to: stack)
        stack.setCustomSpacing(16, after: headerRow)

        configureCheckbox(gpsDrawLinesCheckbox, title: L10n.t("Settings.GpsDrawLinesBetweenPoints"))
        addFullWidth(indented(gpsDrawLinesCheckbox, by: 4), to: stack)
        configureTextField(gpsLineDistanceField, width: 310)
        addFullWidth(formRow(L10n.t("Settings.GpsLineMinimumDistancePixels"), gpsLineDistanceField, labelWidth: gpsLabelWidth), to: stack)

        configureCheckbox(gpsLargePointsCheckbox, title: L10n.t("Settings.GpsDrawLargePoints"))
        addFullWidth(indented(gpsLargePointsCheckbox, by: 4), to: stack)
        configureTextField(gpsTrackWidthField, width: 310)
        addFullWidth(formRow(L10n.t("Settings.GpxTrackDrawingWidth"), gpsTrackWidthField, labelWidth: gpsLabelWidth), to: stack)

        let colorsHeading = NSTextField(wrappingLabelWithString: L10n.t("Settings.GpsTrackPointColors"))
        colorsHeading.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        colorsHeading.textColor = ThemeUI.text
        addFullWidth(colorsHeading, to: stack)

        let colorTitles: [(GpsTrackColorMode, String)] = [
            (.singleColor, L10n.t("Settings.GpsColorSingle")),
            (.speed, L10n.t("Settings.GpsColorSpeed")),
            (.fixedValue, L10n.t("Settings.GpsColorFixedValue")),
            (.referenceId, L10n.t("Settings.GpsColorReferenceId")),
            (.timestamp, L10n.t("Settings.GpsColorTimestamp")),
            (.heatmap, L10n.t("Settings.GpsColorHeatmap")),
        ]
        gpsColorRadioButtons = []
        for (mode, title) in colorTitles {
            let radio = NSButton(radioButtonWithTitle: title, target: self, action: #selector(gpsColorModeChanged(_:)))
            radio.tag = mode.rawValue
            radio.font = NSFont.systemFont(ofSize: 12)
            radio.translatesAutoresizingMaskIntoConstraints = false
            gpsColorRadioButtons.append(radio)
            if mode == .speed {
                configurePopup(gpsSpeedProfilePopup, width: 310)
                gpsSpeedProfilePopup.addItem(withTitle: L10n.t("Settings.GpsSpeedProfileCar"))
                gpsSpeedProfilePopup.lastItem?.representedObject = "Car"
                gpsSpeedProfilePopup.addItem(withTitle: L10n.t("Settings.GpsSpeedProfileBicycle"))
                gpsSpeedProfilePopup.lastItem?.representedObject = "Bicycle"
                gpsSpeedProfilePopup.addItem(withTitle: L10n.t("Settings.GpsSpeedProfileWalk"))
                gpsSpeedProfilePopup.lastItem?.representedObject = "Walk"
                let row = NSStackView(views: [radio, gpsSpeedProfilePopup])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 16
                row.translatesAutoresizingMaskIntoConstraints = false
                addFullWidth(indented(row, by: 26), to: stack)
            } else if mode == .heatmap {
                let swatch = ThemedView()
                swatch.background = NSColor(srgbRed: 0.13, green: 0.55, blue: 0.85, alpha: 0.65)
                swatch.drawsBorder = true
                swatch.translatesAutoresizingMaskIntoConstraints = false
                swatch.widthAnchor.constraint(equalToConstant: 22).isActive = true
                swatch.heightAnchor.constraint(equalToConstant: 22).isActive = true
                gpsHeatmapBlendPopup.addItem(withTitle: L10n.t("Settings.GpsHeatmapBlendNormal"))
                gpsHeatmapBlendPopup.lastItem?.representedObject = GpsHeatmapBlendMode.normal.rawValue
                gpsHeatmapBlendPopup.addItem(withTitle: L10n.t("Settings.GpsHeatmapBlendAdditive"))
                gpsHeatmapBlendPopup.lastItem?.representedObject = GpsHeatmapBlendMode.additive.rawValue
                gpsHeatmapBlendPopup.addItem(withTitle: L10n.t("Settings.GpsHeatmapBlendMultiply"))
                gpsHeatmapBlendPopup.lastItem?.representedObject = GpsHeatmapBlendMode.multiply.rawValue
                configurePopup(gpsHeatmapBlendPopup, width: 280)
                let row = NSStackView(views: [radio, swatch, gpsHeatmapBlendPopup])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 12
                row.translatesAutoresizingMaskIntoConstraints = false
                addFullWidth(indented(row, by: 26), to: stack)
            } else {
                addFullWidth(indented(radio, by: 26), to: stack)
            }
        }

        // Heatmap overlay adjustment: slider -10...10 with value readout and tick labels.
        gpsHeatmapSlider.minValue = -10
        gpsHeatmapSlider.maxValue = 10
        gpsHeatmapSlider.isContinuous = true
        gpsHeatmapSlider.target = self
        gpsHeatmapSlider.action = #selector(gpsHeatmapSliderChanged(_:))
        gpsHeatmapSlider.translatesAutoresizingMaskIntoConstraints = false
        gpsHeatmapValueLabel.translatesAutoresizingMaskIntoConstraints = false
        let sliderHeader = NSStackView(views: [gpsHeatmapSlider, gpsHeatmapValueLabel])
        sliderHeader.orientation = .horizontal
        sliderHeader.alignment = .centerY
        sliderHeader.spacing = 8
        gpsHeatmapSlider.widthAnchor.constraint(equalToConstant: 270).isActive = true
        gpsHeatmapValueLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true
        sliderHeader.translatesAutoresizingMaskIntoConstraints = false
        let tickLabels = ["-10", "-5", "0", "5", "10"].map { text -> NSTextField in
            let label = NSTextField.label(text, size: 11, color: ThemeUI.mutedText)
            label.alignment = text == "-10" ? .left : (text == "10" ? .right : .center)
            return label
        }
        let tickRow = NSStackView(views: tickLabels)
        tickRow.orientation = .horizontal
        tickRow.distribution = .fillEqually
        tickRow.translatesAutoresizingMaskIntoConstraints = false
        let sliderStack = NSStackView(views: [sliderHeader, tickRow])
        sliderStack.orientation = .vertical
        sliderStack.alignment = .leading
        sliderStack.spacing = 2
        sliderStack.translatesAutoresizingMaskIntoConstraints = false
        tickRow.widthAnchor.constraint(equalToConstant: 270).isActive = true
        let adjustLabel = NSTextField(wrappingLabelWithString: L10n.t("Settings.GpsHeatmapOverlayAdjustment"))
        adjustLabel.font = NSFont.systemFont(ofSize: 12)
        adjustLabel.textColor = ThemeUI.mutedText
        adjustLabel.alignment = .right
        adjustLabel.translatesAutoresizingMaskIntoConstraints = false
        adjustLabel.widthAnchor.constraint(equalToConstant: gpsLabelWidth).isActive = true
        let adjustRow = NSStackView(views: [adjustLabel, sliderStack])
        adjustRow.orientation = .horizontal
        adjustRow.alignment = .top
        adjustRow.spacing = 8
        adjustRow.translatesAutoresizingMaskIntoConstraints = false
        addFullWidth(adjustRow, to: stack)

        configureCheckbox(gpsHeatmapTargetColorCheckbox, title: L10n.t("Settings.GpsHeatmapUseTargetColor"))
        addFullWidth(indented(gpsHeatmapTargetColorCheckbox, by: 40), to: stack)
        return view
    }

    @objc private func gpsColorModeChanged(_ sender: NSButton) {
        selectedGpsColorMode = GpsTrackColorMode(rawValue: sender.tag) ?? .singleColor
        for button in gpsColorRadioButtons {
            button.state = button === sender ? .on : .off
        }
        updateGpsOptionAvailability()
    }

    @objc private func gpsHeatmapSliderChanged(_ sender: NSSlider) {
        gpsHeatmapValueLabel.stringValue = formatAdjustment(sender.doubleValue)
    }

    private func updateGpsOptionAvailability() {
        let isSpeed = selectedGpsColorMode == .speed
        let isHeatmap = selectedGpsColorMode == .heatmap
        gpsSpeedProfilePopup.isEnabled = isSpeed
        gpsHeatmapBlendPopup.isEnabled = isHeatmap
        gpsHeatmapSlider.isEnabled = isHeatmap
        gpsHeatmapTargetColorCheckbox.isEnabled = isHeatmap
        gpsHeatmapValueLabel.textColor = isHeatmap ? ThemeUI.mutedText : ThemeUI.mutedText.withAlphaComponent(0.4)
    }

    // MARK: Sources tab

    private func buildSourcesTab() -> NSView {
        let root = ThemedView()
        root.background = ThemeUI.window

        // Left column: source list + Add/Delete.
        let listTitle = NSTextField.label(L10n.t("Settings.Sources"), size: 12, color: ThemeUI.text, weight: .semibold)
        listTitle.translatesAutoresizingMaskIntoConstraints = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("source"))
        column.width = 220
        column.resizingMask = .autoresizingMask
        sourcesTable.addTableColumn(column)
        sourcesTable.headerView = nil
        sourcesTable.rowHeight = 22
        sourcesTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        sourcesTable.dataSource = self
        sourcesTable.delegate = self
        sourcesTable.allowsMultipleSelection = false
        sourcesTable.allowsEmptySelection = false
        sourcesScroll = NSScrollView()
        sourcesScroll.translatesAutoresizingMaskIntoConstraints = false
        sourcesScroll.documentView = sourcesTable
        sourcesScroll.hasVerticalScroller = true
        sourcesScroll.autohidesScrollers = true
        sourcesScroll.borderType = .bezelBorder
        sourcesScroll.backgroundColor = ThemeUI.surface
        let addButton = makeButton(L10n.t("Common.Add"), action: #selector(addSourceClicked(_:)))
        addButton.widthAnchor.constraint(equalToConstant: 72).isActive = true
        let deleteButton = makeButton(L10n.t("Common.Delete"), action: #selector(removeSourceClicked(_:)))
        deleteButton.widthAnchor.constraint(equalToConstant: 72).isActive = true
        let listButtons = NSStackView(views: [NSView(), addButton, deleteButton])
        listButtons.orientation = .horizontal
        listButtons.spacing = 6
        listButtons.translatesAutoresizingMaskIntoConstraints = false
        let leftColumn = NSStackView(views: [listTitle, sourcesScroll, listButtons])
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 6
        leftColumn.translatesAutoresizingMaskIntoConstraints = false
        sourcesScroll.widthAnchor.constraint(equalTo: leftColumn.widthAnchor).isActive = true
        listButtons.widthAnchor.constraint(equalTo: leftColumn.widthAnchor).isActive = true
        root.addSubview(leftColumn)

        // Right column: scrollable form for the selected source.
        let formScroll = NSScrollView()
        formScroll.translatesAutoresizingMaskIntoConstraints = false
        formScroll.hasVerticalScroller = true
        formScroll.autohidesScrollers = true
        formScroll.drawsBackground = false
        formScroll.borderType = .noBorder
        let document = FlippedContainerView()
        document.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        formScroll.documentView = document
        root.addSubview(formScroll)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: formScroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: formScroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: formScroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 0),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 0),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: 0),
        ])
        let sourceLabelWidth: CGFloat = 110
        configureTextField(sourceNameField)
        configureTextField(sourceMapZoomField, width: 80)
        configureTextField(sourceImageZoomField, width: 80)
        configureTextField(sourceTokenField)
        configureTextField(sourceAttributionField)
        configureTextField(sourceAttributionUrlField)
        let urlScroll = makeTextScroll(sourceUrlTextView, height: 64, monospaced: true)
        let etagScroll = makeTextScroll(sourceEtagsTextView, height: 56, monospaced: true)
        let md5Scroll = makeTextScroll(sourceMd5sTextView, height: 56, monospaced: true)
        configureCheckbox(sourceVisibleCheckbox, title: L10n.t("Settings.VisibleByDefault"))
        configureCheckbox(sourceKnownCheckbox, title: L10n.t("Settings.KnownSource"))
        configureCheckbox(sourceSmoothZoomCheckbox, title: L10n.t("Settings.ExperimentalSmoothZoom"))

        addFullWidth(formRow(L10n.t("Settings.SourceName"), sourceNameField, labelWidth: sourceLabelWidth), to: stack)
        addFullWidth(formRow(L10n.t("Settings.SourceUrl"), urlScroll, labelWidth: sourceLabelWidth, topAligned: true), to: stack)
        addFullWidth(formRow(L10n.t("Settings.MapMaxZoom"), sourceMapZoomField, labelWidth: sourceLabelWidth), to: stack)
        addFullWidth(formRow(L10n.t("Settings.ImageMaxZoom"), sourceImageZoomField, labelWidth: sourceLabelWidth), to: stack)
        addFullWidth(formRow(L10n.t("Settings.ApiKeyToken"), sourceTokenField, labelWidth: sourceLabelWidth), to: stack)
        addFullWidth(formRow(L10n.t("Settings.AttributionText"), sourceAttributionField, labelWidth: sourceLabelWidth), to: stack)
        addFullWidth(formRow(L10n.t("Settings.AttributionUrl"), sourceAttributionUrlField, labelWidth: sourceLabelWidth), to: stack)
        addFullWidth(formRow(L10n.t("Settings.NoTileEtag"), etagScroll, labelWidth: sourceLabelWidth, topAligned: true), to: stack)
        addFullWidth(formRow(L10n.t("Settings.NoTileMd5"), md5Scroll, labelWidth: sourceLabelWidth, topAligned: true), to: stack)
        addFullWidth(indented(sourceVisibleCheckbox, by: sourceLabelWidth + 8), to: stack)
        addFullWidth(indented(sourceKnownCheckbox, by: sourceLabelWidth + 8), to: stack)
        addFullWidth(indented(sourceSmoothZoomCheckbox, by: sourceLabelWidth + 8), to: stack)
        let urlHelp = helpLabel(L10n.t("Settings.UrlHelp"))
        addFullWidth(indented(urlHelp, by: sourceLabelWidth + 8), to: stack)

        NSLayoutConstraint.activate([
            leftColumn.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            leftColumn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            leftColumn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            leftColumn.widthAnchor.constraint(equalToConstant: 250),
            formScroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            formScroll.leadingAnchor.constraint(equalTo: leftColumn.trailingAnchor, constant: 10),
            formScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            formScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        return root
    }

    private func sourceFields() -> [NSControl] {
        [sourceNameField, sourceMapZoomField, sourceImageZoomField, sourceTokenField, sourceAttributionField,
         sourceAttributionUrlField, sourceVisibleCheckbox, sourceKnownCheckbox, sourceSmoothZoomCheckbox]
    }

    private func sourceTextViews() -> [NSTextView] {
        [sourceUrlTextView, sourceEtagsTextView, sourceMd5sTextView]
    }

    private func loadSourceFields() {
        isSyncingSources = true
        defer { isSyncingSources = false }
        guard let index = selectedSourceIndex, working.tileSources.indices.contains(index) else {
            for field in sourceFields() { field.isEnabled = false }
            for view in sourceTextViews() { view.isEditable = false }
            sourceNameField.stringValue = ""
            sourceUrlTextView.string = ""
            sourceMapZoomField.stringValue = ""
            sourceImageZoomField.stringValue = ""
            sourceTokenField.stringValue = ""
            sourceAttributionField.stringValue = ""
            sourceAttributionUrlField.stringValue = ""
            sourceEtagsTextView.string = ""
            sourceMd5sTextView.string = ""
            sourceVisibleCheckbox.state = .off
            sourceKnownCheckbox.state = .off
            sourceSmoothZoomCheckbox.state = .off
            return
        }
        let source = working.tileSources[index]
        for field in sourceFields() { field.isEnabled = true }
        for view in sourceTextViews() { view.isEditable = true }
        sourceNameField.stringValue = source.name
        sourceUrlTextView.string = source.source
        sourceMapZoomField.stringValue = String(source.mapMaxZoom)
        sourceImageZoomField.stringValue = String(source.imageMaxZoom)
        sourceTokenField.stringValue = source.accessToken
        sourceAttributionField.stringValue = source.attributionText
        sourceAttributionUrlField.stringValue = source.attributionUrl
        sourceEtagsTextView.string = source.noTileEtags.joined(separator: "\n")
        sourceMd5sTextView.string = source.noTileMd5s.joined(separator: "\n")
        sourceVisibleCheckbox.state = source.isVisible ? .on : .off
        sourceKnownCheckbox.state = source.isKnownSource ? .on : .off
        sourceSmoothZoomCheckbox.state = working.experimentalSmoothZoom ? .on : .off
    }

    private func parseSignatures(_ text: String) -> [String] {
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Validates the form fields and writes them back into `working.tileSources[index]`.
    private func commitSourceFields(at index: Int) -> Bool {
        guard working.tileSources.indices.contains(index) else { return true }
        let source = working.tileSources[index]
        let name = sourceNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showSettingsAlert(L10n.t("Settings.SourceNameRequired"))
            return false
        }
        if working.tileSources.enumerated().contains(where: { $0.offset != index && $0.element.name == name }) {
            showSettingsAlert(L10n.t("Settings.SourceNameDuplicate"))
            return false
        }
        let url = sourceUrlTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            showSettingsAlert(L10n.t("Settings.SourceUrlRequired"))
            return false
        }
        guard let mapZoom = SettingsFieldParser.parseInteger(sourceMapZoomField.stringValue, min: 0, max: GeoConverter.maxZoom),
              let imageZoom = SettingsFieldParser.parseInteger(sourceImageZoomField.stringValue, min: 0, max: GeoConverter.maxZoom) else {
            showSettingsAlert(OSMMessageFormat.format(L10n.t("Settings.ZoomRangeRequired"), [String(0), String(GeoConverter.maxZoom)]))
            return false
        }
        let oldName = source.name
        source.name = name
        source.source = url
        source.mapMaxZoom = mapZoom
        source.imageMaxZoom = imageZoom
        source.accessToken = sourceTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        source.attributionText = sourceAttributionField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        source.attributionUrl = sourceAttributionUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        source.noTileEtags = parseSignatures(sourceEtagsTextView.string)
        source.noTileMd5s = parseSignatures(sourceMd5sTextView.string)
        source.isVisible = sourceVisibleCheckbox.state == .on
        source.isKnownSource = sourceKnownCheckbox.state == .on
        working.experimentalSmoothZoom = sourceSmoothZoomCheckbox.state == .on
        if working.activeSourceName == oldName {
            working.activeSourceName = name
        }
        if oldName != name || source.source == url {
            // Keep raster layers that reference this source in sync with its new name/URL.
            for layer in working.imageLayers where layer.kind == .raster && !layer.isReferenceImage && layer.sourceName == oldName {
                layer.sourceName = name
                layer.source = url
                if layer.name == oldName { layer.name = name }
            }
        }
        sourcesTable.reloadData()
        return true
    }

    private func commitSelectedSourceFields() -> Bool {
        guard let index = selectedSourceIndex else { return true }
        return commitSourceFields(at: index)
    }

    private func refreshSourceSelection() {
        isSyncingSources = true
        let row = selectedSourceIndex ?? 0
        if working.tileSources.indices.contains(row) {
            sourcesTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            sourcesTable.scrollRowToVisible(row)
        }
        isSyncingSources = false
    }

    private func showSettingsAlert(_ message: String, title: String? = nil) {
        Alerts.showError(on: window, title: title ?? L10n.t("Settings.Title"), message: message)
    }

    @objc private func addSourceClicked(_ sender: Any?) {
        guard commitSelectedSourceFields() else { return }
        let baseName = L10n.t("Settings.NewSource")
        var candidate = baseName
        var suffix = 2
        while working.tileSources.contains(where: { $0.name == candidate }) {
            candidate = "\(baseName) \(suffix)"
            suffix += 1
        }
        let preset = TileSourcePreset(
            name: candidate,
            source: "xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png",
            mapMaxZoom: GeoConverter.maxZoom,
            imageMaxZoom: GeoConverter.maxZoom,
            isKnownSource: false,
            attributionText: "© OpenStreetMap contributors",
            attributionUrl: "https://www.openstreetmap.org/copyright",
            isVisible: true)
        working.tileSources.append(preset)
        selectedSourceIndex = working.tileSources.count - 1
        sourcesTable.reloadData()
        refreshSourceSelection()
        loadSourceFields()
    }

    @objc private func removeSourceClicked(_ sender: Any?) {
        guard let index = selectedSourceIndex, working.tileSources.indices.contains(index) else { return }
        guard working.tileSources.count > 1 else {
            showSettingsAlert(L10n.t("Settings.KeepOneSource"))
            return
        }
        let removed = working.tileSources.remove(at: index)
        if working.activeSourceName == removed.name {
            working.activeSourceName = working.tileSources.first?.name ?? ""
        }
        selectedSourceIndex = min(index, working.tileSources.count - 1)
        sourcesTable.reloadData()
        refreshSourceSelection()
        loadSourceFields()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        working.tileSources.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("sourceCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.systemFont(ofSize: 12)
            field.lineBreakMode = .byTruncatingTail
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        guard working.tileSources.indices.contains(row) else { return cell }
        let source = working.tileSources[row]
        let isActive = source.name == working.activeSourceName
        cell.textField?.stringValue = (isActive ? "● " : "   ") + source.name
        cell.textField?.textColor = ThemeUI.text
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSources else { return }
        let row = sourcesTable.selectedRow
        if let previous = selectedSourceIndex, previous != row {
            if !commitSourceFields(at: previous) {
                isSyncingSources = true
                sourcesTable.selectRowIndexes(IndexSet(integer: previous), byExtendingSelection: false)
                isSyncingSources = false
                return
            }
        }
        selectedSourceIndex = (row >= 0 && row < working.tileSources.count) ? row : nil
        loadSourceFields()
    }

    // MARK: - Populate

    private func populate() {
        reloadThemes(selecting: working.themeId)

        languagePopup.removeAllItems()
        let languageTitles: [String: String] = [
            LocalizationService.systemLanguageId: L10n.t("Language.System"),
            "en": L10n.t("Language.English"),
            "zh-Hans": L10n.t("Language.SimplifiedChinese"),
            "zh-Hant": L10n.t("Language.TraditionalChinese"),
            "ja": L10n.t("Language.Japanese"),
            "de": L10n.t("Language.German"),
            "ru": L10n.t("Language.Russian"),
        ]
        for language in LocalizationService.shared.languages {
            languagePopup.addItem(withTitle: languageTitles[language.id] ?? language.displayName)
            languagePopup.lastItem?.representedObject = language.id
        }
        let normalizedLanguage = LocalizationService.normalizeLanguageId(working.languageId)
        if let index = languagePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == normalizedLanguage }) {
            languagePopup.selectItem(at: index)
        }

        // Data tab
        let definitions = ProjectionService.getDefinitions()
        importProjectionPopup.removeAllItems()
        displayAlignmentPopup.removeAllItems()
        for definition in definitions {
            importProjectionPopup.addItem(withTitle: definition.name)
            importProjectionPopup.lastItem?.representedObject = definition.id
            displayAlignmentPopup.addItem(withTitle: definition.name)
            displayAlignmentPopup.lastItem?.representedObject = definition.id
        }
        let importId = ProjectionService.normalizeProjectionId(working.defaultImportProjectionId)
        if let index = importProjectionPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == importId }) {
            importProjectionPopup.selectItem(at: index)
        }
        customImportWktTextView.string = working.customImportProjectionWkt
        let displayId = ProjectionService.normalizeProjectionId(working.displayAlignmentProjectionId)
        if let index = displayAlignmentPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == displayId }) {
            displayAlignmentPopup.selectItem(at: index)
        }
        customDisplayWktTextView.string = working.customDisplayAlignmentProjectionWkt
        displayOffsetXField.stringValue = formatNumber(working.displayAlignmentOffsetX)
        displayOffsetYField.stringValue = formatNumber(working.displayAlignmentOffsetY)
        updateProjectionFieldAvailability()

        tilePerformancePopup.addItem(withTitle: L10n.t("Settings.TilePerformanceResponsive"))
        tilePerformancePopup.lastItem?.representedObject = TilePerformanceMode.responsive.rawValue
        tilePerformancePopup.addItem(withTitle: L10n.t("Settings.TilePerformanceMemorySaver"))
        tilePerformancePopup.lastItem?.representedObject = TilePerformanceMode.memorySaver.rawValue
        let performanceIndex = tilePerformancePopup.itemArray.firstIndex { ($0.representedObject as? Int) == working.tilePerformanceMode.rawValue } ?? 0
        tilePerformancePopup.selectItem(at: performanceIndex)
        tileCacheDaysField.stringValue = String(working.tileCacheMaxAgeDays)

        autosaveEnabledCheckbox.state = working.autosaveEnabled ? .on : .off
        autosaveIntervalField.stringValue = String(working.autosaveIntervalSeconds)
        autosaveFilesField.stringValue = String(working.autosaveFilesPerLayer)
        keepBackupCheckbox.state = working.keepBackupFileOnSave ? .on : .off
        notifyOnSaveCheckbox.state = working.notifyOnEverySave ? .on : .off
        debugModeCheckbox.state = working.debugMode ? .on : .off

        // GPS tab
        gpsDrawLinesCheckbox.state = working.gpsDrawLinesBetweenPoints ? .on : .off
        gpsLineDistanceField.stringValue = String(working.gpsLineMinimumDistancePixels)
        gpsLargePointsCheckbox.state = working.gpsDrawLargeGpsPoints ? .on : .off
        gpsTrackWidthField.stringValue = formatNumber(working.gpsTrackDrawingWidth)
        selectedGpsColorMode = working.gpsTrackColorMode
        for button in gpsColorRadioButtons {
            button.state = button.tag == working.gpsTrackColorMode.rawValue ? .on : .off
        }
        if let index = gpsSpeedProfilePopup.itemArray.firstIndex(where: { (($0.representedObject as? String) ?? "").caseInsensitiveCompare(working.gpsSpeedProfile) == .orderedSame }) {
            gpsSpeedProfilePopup.selectItem(at: index)
        } else if gpsSpeedProfilePopup.numberOfItems > 0 {
            gpsSpeedProfilePopup.selectItem(at: 0)
        }
        if let index = gpsHeatmapBlendPopup.itemArray.firstIndex(where: { ($0.representedObject as? Int) == working.gpsHeatmapBlendMode.rawValue }) {
            gpsHeatmapBlendPopup.selectItem(at: index)
        }
        let adjustment = min(max(working.gpsHeatmapOverlayAdjustment, -10), 10)
        gpsHeatmapSlider.doubleValue = adjustment
        gpsHeatmapValueLabel.stringValue = formatAdjustment(adjustment)
        gpsHeatmapTargetColorCheckbox.state = working.gpsHeatmapUseTargetColor ? .on : .off
        updateGpsOptionAvailability()

        // Sources tab
        let activeIndex = working.tileSources.firstIndex { $0.name == working.activeSourceName } ?? 0
        selectedSourceIndex = working.tileSources.isEmpty ? nil : activeIndex
        sourcesTable.reloadData()
        refreshSourceSelection()
        loadSourceFields()

        selectTab(initialSection)
    }

    private func formatNumber(_ value: Double) -> String {
        if value.isFinite, value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }

    private func formatAdjustment(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }

    // MARK: - Data validation

    @objc private func projectionSelectionChanged(_ sender: Any?) {
        updateProjectionFieldAvailability()
    }

    private func updateProjectionFieldAvailability() {
        let importCustom = (importProjectionPopup.selectedItem?.representedObject as? String) == ProjectionService.customWktId
        customImportWktTextView.isEditable = importCustom
        customImportWktTextView.drawsBackground = true
        customImportWktTextView.backgroundColor = importCustom ? ThemeUI.surface : ThemeUI.surfaceAlt
        customImportWktScroll.alphaValue = importCustom ? 1.0 : 0.6
        let displayCustom = (displayAlignmentPopup.selectedItem?.representedObject as? String) == ProjectionService.customWktId
        customDisplayWktTextView.isEditable = displayCustom
        customDisplayWktTextView.drawsBackground = true
        customDisplayWktTextView.backgroundColor = displayCustom ? ThemeUI.surface : ThemeUI.surfaceAlt
        customDisplayWktScroll.alphaValue = displayCustom ? 1.0 : 0.6
    }

    private func parseFiniteDouble(_ text: String) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else { return nil }
        return value
    }

    private func saveProjectionFields() -> Bool {
        let importId = (importProjectionPopup.selectedItem?.representedObject as? String) ?? ProjectionService.wgs84Id
        let importWkt = customImportWktTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if importId == ProjectionService.customWktId {
            do {
                _ = try ProjectionService.createImportTransform(wkt: importWkt)
            } catch {
                showSettingsAlert(error.localizedDescription)
                return false
            }
        }
        let displayId = (displayAlignmentPopup.selectedItem?.representedObject as? String) ?? ProjectionService.wgs84Id
        let displayWkt = customDisplayWktTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let offsetX = parseFiniteDouble(displayOffsetXField.stringValue),
              let offsetY = parseFiniteDouble(displayOffsetYField.stringValue) else {
            showSettingsAlert(L10n.t("Settings.DisplayAlignmentOffsetRequired"))
            return false
        }
        do {
            _ = try MapDisplayTransform.create(MapDisplayAlignmentOptions(
                projectionId: displayId,
                customProjectionWkt: displayWkt,
                offsetX: offsetX,
                offsetY: offsetY))
        } catch {
            showSettingsAlert(error.localizedDescription)
            return false
        }
        working.defaultImportProjectionId = importId
        working.customImportProjectionWkt = importWkt
        working.displayAlignmentProjectionId = displayId
        working.customDisplayAlignmentProjectionWkt = displayWkt
        working.displayAlignmentOffsetX = offsetX
        working.displayAlignmentOffsetY = offsetY
        return true
    }

    private func saveTileCacheFields() -> Bool {
        if let raw = tilePerformancePopup.selectedItem?.representedObject as? Int, let mode = TilePerformanceMode(rawValue: raw) {
            working.tilePerformanceMode = mode
        } else {
            working.tilePerformanceMode = .responsive
        }
        guard let days = SettingsFieldParser.parseInteger(tileCacheDaysField.stringValue, min: AppSettings.minTileCacheMaxAgeDays, max: AppSettings.maxTileCacheMaxAgeDays) else {
            showSettingsAlert(OSMMessageFormat.format(L10n.t("Settings.TileCacheDaysRange"), [String(AppSettings.minTileCacheMaxAgeDays), String(AppSettings.maxTileCacheMaxAgeDays)]))
            return false
        }
        working.tileCacheMaxAgeDays = days
        return true
    }

    private func saveBackupFields() -> Bool {
        guard let interval = SettingsFieldParser.parseInteger(autosaveIntervalField.stringValue, min: AppSettings.minAutosaveIntervalSeconds, max: AppSettings.maxAutosaveIntervalSeconds) else {
            showSettingsAlert(OSMMessageFormat.format(L10n.t("Settings.AutosaveIntervalRange"), [String(AppSettings.minAutosaveIntervalSeconds), String(AppSettings.maxAutosaveIntervalSeconds)]))
            return false
        }
        guard let files = SettingsFieldParser.parseInteger(autosaveFilesField.stringValue, min: AppSettings.minAutosaveFilesPerLayer, max: AppSettings.maxAutosaveFilesPerLayer) else {
            showSettingsAlert(OSMMessageFormat.format(L10n.t("Settings.AutosaveFilesPerLayerRange"), [String(AppSettings.minAutosaveFilesPerLayer), String(AppSettings.maxAutosaveFilesPerLayer)]))
            return false
        }
        working.autosaveEnabled = autosaveEnabledCheckbox.state == .on
        working.autosaveIntervalSeconds = interval
        working.autosaveFilesPerLayer = files
        working.keepBackupFileOnSave = keepBackupCheckbox.state == .on
        working.notifyOnEverySave = notifyOnSaveCheckbox.state == .on
        working.debugMode = debugModeCheckbox.state == .on
        return true
    }

    private func saveGpsFields() -> Bool {
        let distanceText = gpsLineDistanceField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let minimumDistance = Int(distanceText) else {
            showSettingsAlert(L10n.t("Settings.GpsLineMinimumDistanceRequired"))
            return false
        }
        let widthText = gpsTrackWidthField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let drawingWidth = Double(widthText), drawingWidth.isFinite else {
            showSettingsAlert(L10n.t("Settings.GpxTrackDrawingWidthRequired"))
            return false
        }
        guard minimumDistance >= 0, drawingWidth >= 0 else {
            showSettingsAlert(L10n.t("Settings.GpsNonNegativeRequired"))
            return false
        }
        working.gpsDrawLinesBetweenPoints = gpsDrawLinesCheckbox.state == .on
        working.gpsLineMinimumDistancePixels = minimumDistance
        working.gpsDrawLargeGpsPoints = gpsLargePointsCheckbox.state == .on
        working.gpsTrackDrawingWidth = drawingWidth
        working.gpsTrackColorMode = selectedGpsColorMode
        working.gpsSpeedProfile = (gpsSpeedProfilePopup.selectedItem?.representedObject as? String) ?? "Car"
        let blendRaw = (gpsHeatmapBlendPopup.selectedItem?.representedObject as? Int) ?? 0
        working.gpsHeatmapBlendMode = GpsHeatmapBlendMode(rawValue: blendRaw) ?? .normal
        working.gpsHeatmapOverlayAdjustment = gpsHeatmapSlider.doubleValue
        working.gpsHeatmapUseTargetColor = gpsHeatmapTargetColorCheckbox.state == .on
        return true
    }

    // MARK: - Back / Save

    @objc private func backClicked(_ sender: Any?) {
        onCancel?()
    }

    @objc private func saveClicked(_ sender: Any?) {
        guard commitSelectedSourceFields() else { selectTab(.sources); return }
        guard saveProjectionFields() else { selectTab(.data); return }
        guard saveTileCacheFields() else { selectTab(.data); return }
        guard saveBackupFields() else { selectTab(.data); return }
        guard saveGpsFields() else { selectTab(.gpsPoints); return }

        if let themeId = themePopup.selectedItem?.representedObject as? String {
            working.themeId = themeId
        } else if let theme = selectedTheme {
            working.themeId = theme.id
        }
        if let languageId = languagePopup.selectedItem?.representedObject as? String {
            working.languageId = languageId
        }
        if let index = selectedSourceIndex, working.tileSources.indices.contains(index) {
            working.activeSourceName = working.tileSources[index].name
            working.mapMaxZoom = working.tileSources[index].mapMaxZoom
        } else if let first = working.tileSources.first {
            working.activeSourceName = first.name
            working.mapMaxZoom = first.mapMaxZoom
        }
        AppSettingsService.ensureDefaults(working)
        onApply?(working)
    }
}
