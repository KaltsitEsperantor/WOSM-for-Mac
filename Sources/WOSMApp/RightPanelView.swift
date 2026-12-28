import AppKit
import WOSMCore

/// Right-side dock mirroring the original WPF layout: three bordered cards stacked vertically —
/// Layers (row 0), Tag editor (row 2) and Features + presets/history (row 4).
final class RightPanelView: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSTextFieldDelegate {
    let root = ThemedView()

    // Callbacks
    var onLayersChanged: (() -> Void)?
    var onSessionSelectionChanged: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    /// Applies a preset to the selection (geometry filtering, field dialog and undo happen in the controller).
    var onApplyPreset: ((TagPreset) -> Void)?
    /// Pins a preset to the main toolbar.
    var onPinPreset: ((TagPreset) -> Void)?
    /// Adds the named tile source from Settings as an imagery layer ("choose map" from the Layers card).
    var onAddImagerySource: ((String) -> Void)?

    private let session: EditorSession
    private let settings: AppSettings
    private let presets = PresetService.shared
    private lazy var tagAutocomplete = TagAutocompleteService(presets: presets.presets)
    private let keySuggestionPopup = TagSuggestionPopup()
    private let valueSuggestionPopup = TagSuggestionPopup()

    // Cards
    private let layersCard = RightPanelView.makeCard()
    private let tagCard = RightPanelView.makeCard()
    private let featuresCard = RightPanelView.makeCard()

    // MARK: Layers card state
    private let layersTable = NSTableView()
    private let layersSummary = NSTextField.label("", size: 10, color: ThemeUI.mutedText)
    private let zoomLimitLabel = NSTextField.label("", size: 10, color: ThemeUI.mutedText)
    private let addImageButton = NSButton()
    private let settingsButton = NSButton()
    private let removeLayerButton = NSButton()
    private let optionsBox = ThemedView()
    private let showLayerCheckbox = NSButton()
    private let opacityPercentLabel = NSTextField.label("100%", size: 10, color: ThemeUI.mutedText)
    private let opacitySlider = NSSlider(value: 100, minValue: 0, maxValue: 100, target: nil, action: nil)
    private var layerRows: [MapImageLayer] = []
    private var isReloadingLayers = false

    // MARK: Tag editor card state
    private let tagSummaryLabel = NSTextField.label("No selection", size: 12, color: ThemeUI.text, weight: .semibold)
    private let tagsTable = NSTableView()
    private let keyField = NSTextField()
    private let valueField = NSTextField()
    private let addTagButton = NSButton()
    private var tagRows: [(key: String, value: String)] = []

    // MARK: Features card state
    private let featureCountLabel = NSTextField.label("0 features", size: 10, color: ThemeUI.mutedText)
    private let modifyPresetButton = NSButton()
    private let searchField = NSSearchField()
    private let clearSearchButton = NSButton()
    private let presetHeaderButton = NSButton()
    private let presetContent = NSView()
    private let presetSearchField = NSTextField()
    private let presetPopup = NSPopUpButton()
    private let presetSummaryLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let applyPresetButton = NSButton()
    private let pinPresetButton = NSButton()
    private var presetMatches: [TagPreset] = []

    private let historyHeaderButton = NSButton()
    private let historyContent = NSView()
    private let historyTable = NSTableView()
    private let restoreHistoryButton = NSButton()
    private var historyRows: [(title: String, isApplied: Bool)] = []
    private var isPresetExpanded = false
    private var isHistoryExpanded = false

    private let featuresTable = NSTableView()
    private var featureRows: [MapFeature] = []
    private var isSyncingSelection = false

    init(session: EditorSession, settings: AppSettings) {
        self.session = session
        self.settings = settings
        super.init()
        root.background = ThemeUI.window
        root.translatesAutoresizingMaskIntoConstraints = false
        buildCardsLayout()
        buildLayersCard()
        buildTagCard()
        buildFeaturesCard()
        reloadLayers()
        reloadTags()
        reloadFeatures()
    }

    private static func makeCard() -> ThemedView {
        let card = ThemedView()
        card.background = ThemeUI.surface
        card.drawsBorder = true
        card.cornerRadius = 2
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }

    private func buildCardsLayout() {
        for card in [layersCard, tagCard, featuresCard] { root.addSubview(card) }
        NSLayoutConstraint.activate([
            layersCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            layersCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            layersCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            layersCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
            tagCard.topAnchor.constraint(equalTo: layersCard.bottomAnchor, constant: 6),
            tagCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            tagCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            tagCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            featuresCard.topAnchor.constraint(equalTo: tagCard.bottomAnchor, constant: 6),
            featuresCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            featuresCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            featuresCard.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            featuresCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 170),
        ])
        let layersRatio = layersCard.heightAnchor.constraint(equalTo: tagCard.heightAnchor, multiplier: 1.08)
        layersRatio.priority = NSLayoutConstraint.Priority(700)
        layersRatio.isActive = true
        let featuresRatio = featuresCard.heightAnchor.constraint(equalTo: tagCard.heightAnchor, multiplier: 1.06)
        featuresRatio.priority = NSLayoutConstraint.Priority(700)
        featuresRatio.isActive = true
    }

    // MARK: - Button helpers

    private func smallButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: 11)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    private func iconButton(_ icon: String, size: CGFloat, tooltip: String, action: Selector) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.image = LucideIcon.image(icon, size: size)
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    // MARK: - Layers card

    private func buildLayersCard() {
        let title = NSTextField.label(L10n.t("Main.Layers.Title") == "Main.Layers.Title" ? "Layers" : L10n.t("Main.Layers.Title"), size: 12, color: ThemeUI.text, weight: .semibold)
        zoomLimitLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addImageButton.title = L10n.t("Main.Layers.AddImage") == "Main.Layers.AddImage" ? "Add image" : L10n.t("Main.Layers.AddImage")
        addImageButton.bezelStyle = .rounded
        addImageButton.controlSize = .small
        addImageButton.font = NSFont.systemFont(ofSize: 11)
        addImageButton.target = self
        addImageButton.action = #selector(showAddImageryMenu(_:))
        addImageButton.toolTip = L10n.t("Main.Layers.AddReferenceImage") == "Main.Layers.AddReferenceImage" ? "Add image/PDF" : L10n.t("Main.Layers.AddReferenceImage")
        settingsButton.title = L10n.t("Common.Settings")
        settingsButton.bezelStyle = .rounded
        settingsButton.controlSize = .small
        settingsButton.font = NSFont.systemFont(ofSize: 11)
        settingsButton.target = self
        settingsButton.action = #selector(openSettings(_:))
        removeLayerButton.title = L10n.t("Common.Remove")
        removeLayerButton.bezelStyle = .rounded
        removeLayerButton.controlSize = .small
        removeLayerButton.font = NSFont.systemFont(ofSize: 11)
        removeLayerButton.target = self
        removeLayerButton.action = #selector(removeLayer(_:))
        for b in [addImageButton, settingsButton, removeLayerButton] { b.translatesAutoresizingMaskIntoConstraints = false }

        let header = NSStackView(views: [title, zoomLimitLabel, addImageButton, settingsButton, removeLayerButton])
        header.orientation = .horizontal
        header.spacing = 6
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false
        layersCard.addSubview(header)

        // Selected-layer options card (surfaceAlt, border, radius 2).
        optionsBox.background = ThemeUI.surfaceAlt
        optionsBox.drawsBorder = true
        optionsBox.cornerRadius = 2
        optionsBox.translatesAutoresizingMaskIntoConstraints = false
        layersCard.addSubview(optionsBox)

        showLayerCheckbox.title = L10n.t("Main.Layers.ShowLayer") == "Main.Layers.ShowLayer" ? "Show layer" : L10n.t("Main.Layers.ShowLayer")
        showLayerCheckbox.setButtonType(.switch)
        showLayerCheckbox.font = NSFont.systemFont(ofSize: 11)
        showLayerCheckbox.translatesAutoresizingMaskIntoConstraints = false
        showLayerCheckbox.target = self
        showLayerCheckbox.action = #selector(showLayerCheckChanged(_:))
        let opacityLabel = NSTextField.label(L10n.t("Main.Layers.Opacity") == "Main.Layers.Opacity" ? "Opacity" : L10n.t("Main.Layers.Opacity"), size: 10, color: ThemeUI.mutedText)
        opacityPercentLabel.alignment = .right
        let opacityHeader = NSStackView(views: [opacityLabel, NSView(), opacityPercentLabel])
        opacityHeader.orientation = .horizontal
        opacityHeader.translatesAutoresizingMaskIntoConstraints = false
        opacitySlider.translatesAutoresizingMaskIntoConstraints = false
        opacitySlider.controlSize = .small
        opacitySlider.isContinuous = true
        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged(_:))
        let scaleRow = NSStackView(views: [NSTextField.label("0%", size: 10, color: ThemeUI.mutedText), NSView(), NSTextField.label("50%", size: 10, color: ThemeUI.mutedText), NSView(), NSTextField.label("100%", size: 10, color: ThemeUI.mutedText)])
        scaleRow.orientation = .horizontal
        scaleRow.distribution = .fill
        scaleRow.translatesAutoresizingMaskIntoConstraints = false
        for v in [showLayerCheckbox, opacityHeader, opacitySlider, scaleRow] { optionsBox.addSubview(v) }
        NSLayoutConstraint.activate([
            showLayerCheckbox.topAnchor.constraint(equalTo: optionsBox.topAnchor, constant: 4),
            showLayerCheckbox.leadingAnchor.constraint(equalTo: optionsBox.leadingAnchor, constant: 8),
            opacityHeader.topAnchor.constraint(equalTo: showLayerCheckbox.bottomAnchor, constant: 2),
            opacityHeader.leadingAnchor.constraint(equalTo: optionsBox.leadingAnchor, constant: 8),
            opacityHeader.trailingAnchor.constraint(equalTo: optionsBox.trailingAnchor, constant: -8),
            opacitySlider.topAnchor.constraint(equalTo: opacityHeader.bottomAnchor, constant: 2),
            opacitySlider.leadingAnchor.constraint(equalTo: optionsBox.leadingAnchor, constant: 8),
            opacitySlider.trailingAnchor.constraint(equalTo: optionsBox.trailingAnchor, constant: -8),
            scaleRow.topAnchor.constraint(equalTo: opacitySlider.bottomAnchor, constant: 0),
            scaleRow.leadingAnchor.constraint(equalTo: optionsBox.leadingAnchor, constant: 8),
            scaleRow.trailingAnchor.constraint(equalTo: optionsBox.trailingAnchor, constant: -8),
            scaleRow.bottomAnchor.constraint(equalTo: optionsBox.bottomAnchor, constant: -3),
        ])

        // Layer list.
        configureTable(layersTable, rowHeight: 28)
        layersTable.headerView = nil
        layersTable.allowsEmptySelection = false
        let layerColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("layer"))
        layerColumn.width = 320
        layersTable.addTableColumn(layerColumn)
        let layersScroll = makeScrollView(for: layersTable)
        layersCard.addSubview(layersScroll)
        layersSummary.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: layersCard.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: layersCard.leadingAnchor, constant: 8),
            header.trailingAnchor.constraint(equalTo: layersCard.trailingAnchor, constant: -8),
            title.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            layersScroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            layersScroll.leadingAnchor.constraint(equalTo: layersCard.leadingAnchor, constant: 4),
            layersScroll.trailingAnchor.constraint(equalTo: layersCard.trailingAnchor, constant: -4),
            layersScroll.bottomAnchor.constraint(equalTo: optionsBox.topAnchor, constant: -4),
            optionsBox.leadingAnchor.constraint(equalTo: layersCard.leadingAnchor, constant: 8),
            optionsBox.trailingAnchor.constraint(equalTo: layersCard.trailingAnchor, constant: -8),
            optionsBox.bottomAnchor.constraint(equalTo: layersCard.bottomAnchor, constant: -8),
        ])
    }

    // MARK: - Tag editor card

    private func buildTagCard() {
        tagSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        tagSummaryLabel.lineBreakMode = .byTruncatingTail
        tagCard.addSubview(tagSummaryLabel)

        configureTable(tagsTable, rowHeight: 24)
        let keyColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("key"))
        keyColumn.title = "Key"
        keyColumn.width = 108
        keyColumn.minWidth = 70
        let valueColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
        valueColumn.title = "Value"
        valueColumn.width = 170
        let deleteColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("delete"))
        deleteColumn.title = ""
        deleteColumn.width = 28
        deleteColumn.minWidth = 28
        deleteColumn.maxWidth = 28
        tagsTable.addTableColumn(keyColumn)
        tagsTable.addTableColumn(valueColumn)
        tagsTable.addTableColumn(deleteColumn)
        tagsTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let tagsScroll = makeScrollView(for: tagsTable)
        tagCard.addSubview(tagsScroll)

        keyField.translatesAutoresizingMaskIntoConstraints = false
        keyField.controlSize = .small
        keyField.font = NSFont.systemFont(ofSize: 11)
        keyField.placeholderString = "Key"
        keyField.delegate = self
        keyField.isAutomaticTextCompletionEnabled = false
        valueField.translatesAutoresizingMaskIntoConstraints = false
        valueField.controlSize = .small
        valueField.font = NSFont.systemFont(ofSize: 11)
        valueField.placeholderString = "Value"
        valueField.delegate = self
        addTagButton.title = L10n.t("Common.Add")
        addTagButton.bezelStyle = .rounded
        addTagButton.controlSize = .small
        addTagButton.font = NSFont.systemFont(ofSize: 11)
        addTagButton.target = self
        addTagButton.action = #selector(applyTag(_:))
        let addRow = NSStackView(views: [keyField, valueField, addTagButton])
        addRow.orientation = .horizontal
        addRow.spacing = 4
        addRow.translatesAutoresizingMaskIntoConstraints = false
        tagCard.addSubview(addRow)

        NSLayoutConstraint.activate([
            tagSummaryLabel.topAnchor.constraint(equalTo: tagCard.topAnchor, constant: 6),
            tagSummaryLabel.leadingAnchor.constraint(equalTo: tagCard.leadingAnchor, constant: 8),
            tagSummaryLabel.trailingAnchor.constraint(equalTo: tagCard.trailingAnchor, constant: -8),
            tagsScroll.topAnchor.constraint(equalTo: tagSummaryLabel.bottomAnchor, constant: 4),
            tagsScroll.leadingAnchor.constraint(equalTo: tagCard.leadingAnchor, constant: 4),
            tagsScroll.trailingAnchor.constraint(equalTo: tagCard.trailingAnchor, constant: -4),
            tagsScroll.bottomAnchor.constraint(equalTo: addRow.topAnchor, constant: -4),
            addRow.leadingAnchor.constraint(equalTo: tagCard.leadingAnchor, constant: 8),
            addRow.trailingAnchor.constraint(equalTo: tagCard.trailingAnchor, constant: -8),
            addRow.bottomAnchor.constraint(equalTo: tagCard.bottomAnchor, constant: -8),
            keyField.widthAnchor.constraint(equalTo: valueField.widthAnchor, multiplier: 0.62),
        ])
    }

    // MARK: - Features card

    private func buildFeaturesCard() {
        let title = NSTextField.label(L10n.t("Main.Features.Title") == "Main.Features.Title" ? "Map features" : L10n.t("Main.Features.Title"), size: 12, color: ThemeUI.text, weight: .semibold)
        modifyPresetButton.title = L10n.t("Main.Presets.Modify") == "Main.Presets.Modify" ? "Modify preset..." : L10n.t("Main.Presets.Modify")
        modifyPresetButton.bezelStyle = .rounded
        modifyPresetButton.controlSize = .small
        modifyPresetButton.font = NSFont.systemFont(ofSize: 11)
        modifyPresetButton.target = self
        modifyPresetButton.action = #selector(modifyPresetClicked(_:))
        modifyPresetButton.toolTip = L10n.t("Main.Presets.Modify")
        modifyPresetButton.isEnabled = false
        let header = NSStackView(views: [title, featureCountLabel, NSView(), modifyPresetButton])
        header.orientation = .horizontal
        header.spacing = 6
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        // Feature search row: search icon, search field, clear button.
        let searchIcon = NSImageView()
        searchIcon.image = LucideIcon.image("search", size: 16)
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .small
        searchField.font = NSFont.systemFont(ofSize: 11)
        searchField.placeholderString = L10n.t("Main.Features.SearchTooltip") == "Main.Features.SearchTooltip" ? "Search features by ID, type, OSM ID, or tags" : L10n.t("Main.Features.SearchTooltip")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        clearSearchButton.image = LucideIcon.image("x", size: 14)
        clearSearchButton.isBordered = false
        clearSearchButton.imagePosition = .imageOnly
        clearSearchButton.toolTip = L10n.t("Main.Features.ClearSearch") == "Main.Features.ClearSearch" ? "Clear search" : L10n.t("Main.Features.ClearSearch")
        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearch(_:))
        clearSearchButton.translatesAutoresizingMaskIntoConstraints = false
        let searchRow = NSStackView(views: [searchIcon, searchField, clearSearchButton])
        searchRow.orientation = .horizontal
        searchRow.spacing = 4
        searchRow.alignment = .centerY
        searchRow.translatesAutoresizingMaskIntoConstraints = false

        // Tag presets expander (visible only when something is selected).
        configureExpanderHeader(presetHeaderButton, title: L10n.t("Main.Presets.Title") == "Main.Presets.Title" ? "Tag presets" : L10n.t("Main.Presets.Title"), expanded: false)
        presetContent.translatesAutoresizingMaskIntoConstraints = false
        presetContent.isHidden = true
        presetSearchField.translatesAutoresizingMaskIntoConstraints = false
        presetSearchField.controlSize = .small
        presetSearchField.font = NSFont.systemFont(ofSize: 11)
        presetSearchField.placeholderString = L10n.t("Main.Presets.Search") == "Main.Presets.Search" ? "Search presets" : L10n.t("Main.Presets.Search")
        presetSearchField.delegate = self
        presetPopup.translatesAutoresizingMaskIntoConstraints = false
        presetPopup.controlSize = .small
        presetPopup.font = NSFont.systemFont(ofSize: 11)
        presetPopup.target = self
        presetPopup.action = #selector(presetSelectionChanged(_:))
        presetSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        presetSummaryLabel.font = NSFont(name: "Menlo", size: 11) ?? NSFont.systemFont(ofSize: 11)
        presetSummaryLabel.lineBreakMode = .byTruncatingTail
        presetSummaryLabel.maximumNumberOfLines = 2
        applyPresetButton.title = L10n.t("Main.Presets.Apply") == "Main.Presets.Apply" ? "Apply preset..." : L10n.t("Main.Presets.Apply")
        applyPresetButton.bezelStyle = .rounded
        applyPresetButton.controlSize = .small
        applyPresetButton.font = NSFont.systemFont(ofSize: 11)
        applyPresetButton.target = self
        applyPresetButton.action = #selector(applySelectedPreset(_:))
        applyPresetButton.isEnabled = false
        pinPresetButton.title = L10n.t("Main.Presets.PinToToolbar") == "Main.Presets.PinToToolbar" ? "Pin to toolbar" : L10n.t("Main.Presets.PinToToolbar")
        pinPresetButton.toolTip = L10n.t("Main.Presets.PinToToolbarTooltip")
        pinPresetButton.bezelStyle = .rounded
        pinPresetButton.controlSize = .small
        pinPresetButton.font = NSFont.systemFont(ofSize: 11)
        pinPresetButton.target = self
        pinPresetButton.action = #selector(pinSelectedPreset(_:))
        pinPresetButton.isEnabled = false
        let presetButtons = NSStackView(views: [NSView(), applyPresetButton, pinPresetButton])
        presetButtons.orientation = .horizontal
        presetButtons.spacing = 6
        presetButtons.translatesAutoresizingMaskIntoConstraints = false
        for v in [presetSearchField, presetPopup, presetSummaryLabel, presetButtons] { presetContent.addSubview(v) }
        NSLayoutConstraint.activate([
            presetSearchField.topAnchor.constraint(equalTo: presetContent.topAnchor, constant: 2),
            presetSearchField.leadingAnchor.constraint(equalTo: presetContent.leadingAnchor),
            presetSearchField.trailingAnchor.constraint(equalTo: presetContent.trailingAnchor),
            presetPopup.topAnchor.constraint(equalTo: presetSearchField.bottomAnchor, constant: 4),
            presetPopup.leadingAnchor.constraint(equalTo: presetContent.leadingAnchor),
            presetPopup.trailingAnchor.constraint(equalTo: presetContent.trailingAnchor),
            presetSummaryLabel.topAnchor.constraint(equalTo: presetPopup.bottomAnchor, constant: 4),
            presetSummaryLabel.leadingAnchor.constraint(equalTo: presetContent.leadingAnchor),
            presetSummaryLabel.trailingAnchor.constraint(equalTo: presetContent.trailingAnchor),
            presetButtons.topAnchor.constraint(equalTo: presetSummaryLabel.bottomAnchor, constant: 4),
            presetButtons.leadingAnchor.constraint(equalTo: presetContent.leadingAnchor),
            presetButtons.trailingAnchor.constraint(equalTo: presetContent.trailingAnchor),
            presetButtons.bottomAnchor.constraint(equalTo: presetContent.bottomAnchor, constant: -2),
        ])

        // Command history expander (always visible, initially collapsed).
        configureExpanderHeader(historyHeaderButton, title: L10n.t("Main.History.Title") == "Main.History.Title" ? "Command history" : L10n.t("Main.History.Title"), expanded: false)
        historyContent.translatesAutoresizingMaskIntoConstraints = false
        historyContent.isHidden = true
        configureTable(historyTable, rowHeight: 20)
        historyTable.headerView = nil
        let historyColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        historyColumn.width = 280
        historyTable.addTableColumn(historyColumn)
        let historyScroll = makeScrollView(for: historyTable)
        restoreHistoryButton.title = L10n.t("Main.History.Restore") == "Main.History.Restore" ? "Restore selected state" : L10n.t("Main.History.Restore")
        restoreHistoryButton.bezelStyle = .rounded
        restoreHistoryButton.controlSize = .small
        restoreHistoryButton.font = NSFont.systemFont(ofSize: 11)
        restoreHistoryButton.target = self
        restoreHistoryButton.action = #selector(restoreHistory(_:))
        restoreHistoryButton.translatesAutoresizingMaskIntoConstraints = false
        historyContent.addSubview(historyScroll)
        historyContent.addSubview(restoreHistoryButton)
        NSLayoutConstraint.activate([
            historyScroll.topAnchor.constraint(equalTo: historyContent.topAnchor, constant: 2),
            historyScroll.leadingAnchor.constraint(equalTo: historyContent.leadingAnchor),
            historyScroll.trailingAnchor.constraint(equalTo: historyContent.trailingAnchor),
            historyScroll.heightAnchor.constraint(equalToConstant: 92),
            restoreHistoryButton.topAnchor.constraint(equalTo: historyScroll.bottomAnchor, constant: 4),
            restoreHistoryButton.trailingAnchor.constraint(equalTo: historyContent.trailingAnchor),
            restoreHistoryButton.bottomAnchor.constraint(equalTo: historyContent.bottomAnchor, constant: -2),
        ])

        // Feature grid: Type | ID | Hidden.
        configureTable(featuresTable, rowHeight: 22)
        featuresTable.allowsMultipleSelection = true
        let typeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("type"))
        typeColumn.title = L10n.t("Main.Features.GeometryType") == "Main.Features.GeometryType" ? "Type" : L10n.t("Main.Features.GeometryType")
        typeColumn.width = 76
        typeColumn.minWidth = 60
        let idColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("id"))
        idColumn.title = L10n.t("Main.Features.Id") == "Main.Features.Id" ? "ID" : L10n.t("Main.Features.Id")
        idColumn.width = 150
        let hiddenColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hidden"))
        hiddenColumn.title = L10n.t("Main.Features.Hidden") == "Main.Features.Hidden" ? "Hidden" : L10n.t("Main.Features.Hidden")
        hiddenColumn.width = 50
        hiddenColumn.minWidth = 46
        featuresTable.addTableColumn(typeColumn)
        featuresTable.addTableColumn(idColumn)
        featuresTable.addTableColumn(hiddenColumn)
        featuresTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let featuresScroll = makeScrollView(for: featuresTable)

        let topStack = NSStackView(views: [header, searchRow, presetHeaderButton, presetContent, historyHeaderButton, historyContent])
        topStack.orientation = .vertical
        topStack.alignment = .leading
        topStack.spacing = 4
        topStack.detachesHiddenViews = true
        topStack.translatesAutoresizingMaskIntoConstraints = false
        featuresCard.addSubview(topStack)
        featuresCard.addSubview(featuresScroll)
        NSLayoutConstraint.activate([
            topStack.topAnchor.constraint(equalTo: featuresCard.topAnchor, constant: 6),
            topStack.leadingAnchor.constraint(equalTo: featuresCard.leadingAnchor, constant: 8),
            topStack.trailingAnchor.constraint(equalTo: featuresCard.trailingAnchor, constant: -8),
            header.widthAnchor.constraint(equalTo: topStack.widthAnchor),
            searchRow.widthAnchor.constraint(equalTo: topStack.widthAnchor),
            presetHeaderButton.widthAnchor.constraint(equalTo: topStack.widthAnchor),
            presetContent.widthAnchor.constraint(equalTo: topStack.widthAnchor),
            historyHeaderButton.widthAnchor.constraint(equalTo: topStack.widthAnchor),
            historyContent.widthAnchor.constraint(equalTo: topStack.widthAnchor),
            featuresScroll.topAnchor.constraint(equalTo: topStack.bottomAnchor, constant: 4),
            featuresScroll.leadingAnchor.constraint(equalTo: featuresCard.leadingAnchor, constant: 4),
            featuresScroll.trailingAnchor.constraint(equalTo: featuresCard.trailingAnchor, constant: -4),
            featuresScroll.bottomAnchor.constraint(equalTo: featuresCard.bottomAnchor, constant: -4),
            featuresScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 70),
        ])
    }

    private func configureExpanderHeader(_ button: NSButton, title: String, expanded: Bool) {
        button.isBordered = false
        button.title = title
        button.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        button.alignment = .left
        button.image = LucideIcon.image(expanded ? "chevron-down" : "chevron-right", size: 12)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(toggleExpander(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    // MARK: - Generic table plumbing

    private func configureTable(_ table: NSTableView, rowHeight: CGFloat) {
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = ThemeUI.surface
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 2, height: 0)
        table.rowHeight = rowHeight
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.translatesAutoresizingMaskIntoConstraints = false
    }

    private func makeScrollView(for table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = ThemeUI.surface
        return scroll
    }

    private func makeTextCell(_ table: NSTableView, identifier: NSUserInterfaceItemIdentifier, font: NSFont, color: NSColor = ThemeUI.text) -> NSTableCellView {
        if let reused = table.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView { return reused }
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.font = font
        field.textColor = color
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: - Reload

    func reloadLayers() {
        isReloadingLayers = true
        defer { isReloadingLayers = false }
        layerRows = settings.imageLayers
        layersTable.reloadData()
        let primary = settings.getActiveLayer()
        if let primary = primary, let row = layerRows.firstIndex(where: { $0 === primary }) {
            layersTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            updateLayerOptions(for: primary)
        } else {
            layersTable.deselectAll(nil)
            updateLayerOptions(for: nil)
        }
        let source = settings.getActiveSource()
        zoomLimitLabel.stringValue = "Map 0-\(settings.mapMaxZoom) / imagery 0-\(source.imageMaxZoom)"
    }

    private func updateLayerOptions(for layer: MapImageLayer?) {
        let enabled = layer != nil
        showLayerCheckbox.isEnabled = enabled
        opacitySlider.isEnabled = enabled
        showLayerCheckbox.state = (layer?.isVisible ?? true) ? .on : .off
        let percent = Int(round((layer?.opacity ?? 1.0) * 100))
        opacitySlider.doubleValue = Double(percent)
        opacityPercentLabel.stringValue = "\(percent)%"
    }

    private var selectedLayer: MapImageLayer? {
        let row = layersTable.selectedRow
        guard row >= 0 && row < layerRows.count else { return nil }
        return layerRows[row]
    }

    func reloadFeatures() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = session.activeLayer.features
        if query.isEmpty {
            featureRows = all
        } else {
            featureRows = all.filter { feature in
                let geometryName = geometryTypeName(feature.geometryType).lowercased()
                if geometryName.contains(query) { return true }
                if feature.id.lowercased().contains(query) { return true }
                if let osmId = feature.osm.map({ "\($0.id)" }), osmId.contains(query) { return true }
                for (k, v) in feature.attributes where k.lowercased().contains(query) || v.lowercased().contains(query) { return true }
                return false
            }
        }
        isSyncingSelection = true
        featuresTable.reloadData()
        var indexes = IndexSet()
        for (row, feature) in featureRows.enumerated() where feature.isSelected { indexes.insert(row) }
        featuresTable.selectRowIndexes(indexes, byExtendingSelection: false)
        isSyncingSelection = false
        clearSearchButton.isEnabled = !query.isEmpty
        let selectedCount = session.selectedFeatures.count
        featureCountLabel.stringValue = selectedCount > 0 ? "\(all.count) · \(selectedCount) selected" : "\(all.count)"
        reloadPresets()
        reloadHistory()
    }

    func reloadTags() {
        let selected = session.selectedFeatures
        addTagButton.isEnabled = selected.count == 1
        keyField.isEnabled = selected.count == 1
        valueField.isEnabled = selected.count == 1
        switch selected.count {
        case 0:
            tagSummaryLabel.stringValue = L10n.t("Main.Tags.NoSelection") == "Main.Tags.NoSelection" ? "No selection" : L10n.t("Main.Tags.NoSelection")
            tagRows = []
        case 1:
            let feature = selected[0]
            let label = MapFeatureLabeler.label(for: feature).map { " — \($0)" } ?? ""
            let osm = feature.osm.map { " #\($0.id)" } ?? ""
            tagSummaryLabel.stringValue = "\(geometryTypeName(feature.geometryType))\(osm)\(label)"
            tagRows = feature.attributes.keys.sorted().map { ($0, feature.attributes[$0] ?? "") }
        default:
            tagSummaryLabel.stringValue = "\(selected.count) features selected"
            tagRows = []
        }
        tagsTable.reloadData()
    }

    private func geometryTypeName(_ type: MapGeometryType) -> String {
        switch type {
        case .point: return "Point"
        case .lineString: return "LineString"
        case .polygon: return "Polygon"
        }
    }

    /// The preset currently highlighted in the presets expander combo box.
    var selectedPreset: TagPreset? {
        let index = presetPopup.indexOfSelectedItem
        guard index >= 0, presetMatches.indices.contains(index) else { return nil }
        return presetMatches[index]
    }

    private func reloadPresets() {
        let selectedCount = session.selectedFeatures.count
        presetHeaderButton.isHidden = selectedCount == 0
        presetContent.isHidden = !(selectedCount > 0 && isPresetExpanded)
        guard selectedCount > 0 else {
            presetMatches = []
            applyPresetButton.isEnabled = false
            pinPresetButton.isEnabled = false
            updateFeaturePresetButton()
            return
        }
        // A single distinct selection geometry filters the list, like the original RefreshPresetList.
        let geometries = Set(session.selectedFeatures.map { $0.geometryType })
        let geometryFilter: MapGeometryType? = geometries.count == 1 ? geometries.first : nil
        let previousId = selectedPreset?.id
        presetMatches = TagPresetCatalog.search(presets.presets, query: presetSearchField.stringValue, geometry: geometryFilter)
        presetPopup.removeAllItems()
        for preset in presetMatches {
            presetPopup.addItem(withTitle: preset.displayName)
        }
        if presetMatches.isEmpty {
            presetPopup.addItem(withTitle: L10n.t("Main.Presets.NoMatches") == "Main.Presets.NoMatches" ? "No matching presets" : L10n.t("Main.Presets.NoMatches"))
            presetPopup.isEnabled = false
            presetSummaryLabel.stringValue = ""
            applyPresetButton.isEnabled = false
            pinPresetButton.isEnabled = false
            updateFeaturePresetButton()
        } else {
            presetPopup.isEnabled = true
            if let previousId = previousId, let index = presetMatches.firstIndex(where: { $0.id == previousId }) {
                presetPopup.selectItem(at: index)
            } else {
                presetPopup.selectItem(at: 0)
            }
            updatePresetSummary()
        }
    }

    private func updatePresetSummary() {
        guard let preset = selectedPreset else {
            presetSummaryLabel.stringValue = ""
            applyPresetButton.isEnabled = false
            pinPresetButton.isEnabled = false
            updateFeaturePresetButton()
            return
        }
        let tags = preset.tags.map { "\($0.key)=\($0.value)" }.joined(separator: "  ")
        presetSummaryLabel.stringValue = tags.isEmpty ? (L10n.t("Main.Presets.NoFixedTags") == "Main.Presets.NoFixedTags" ? "(No fixed tags)" : L10n.t("Main.Presets.NoFixedTags")) : tags
        applyPresetButton.isEnabled = true
        pinPresetButton.isEnabled = true
        updateFeaturePresetButton()
    }

    /// Enables the header "Modify preset..." button only when the selected preset supports at least one selected feature's geometry.
    private func updateFeaturePresetButton() {
        guard let preset = selectedPreset else {
            modifyPresetButton.isEnabled = false
            return
        }
        modifyPresetButton.isEnabled = session.selectedFeatures.contains { TagPresetCatalog.supportsGeometry(preset, $0.geometryType) }
    }

    /// Expands the Tag presets expander and focuses (select-all) its search field (Presets ▸ Open presets panel).
    func showPresetPanel() {
        isPresetExpanded = true
        configureExpanderHeader(presetHeaderButton, title: L10n.t("Main.Presets.Title") == "Main.Presets.Title" ? "Tag presets" : L10n.t("Main.Presets.Title"), expanded: true)
        reloadPresets()
        if let window = presetSearchField.window {
            window.makeFirstResponder(presetSearchField)
            presetSearchField.selectText(nil)
        }
    }

    private func reloadHistory() {
        historyRows = session.commandStack.historyEntries
        historyTable.reloadData()
        restoreHistoryButton.isEnabled = !historyRows.isEmpty
    }

    /// Full refresh after an external (canvas/menu) selection or document change.
    func refreshAll() {
        reloadLayers()
        reloadTags()
        reloadFeatures()
    }

    // MARK: - Layers actions

    /// "添加图片" menu: lists the configured tile sources so the user can choose which map to show.
    @objc private func showAddImageryMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, source) in settings.tileSources.enumerated() {
            let item = NSMenuItem(title: source.name, action: #selector(addImageryFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            let supported = (try? TileSource(preset: source)) != nil
            item.isEnabled = supported
            if !supported { item.toolTip = L10n.t("Main.UnsupportedLegacySource") }
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            onStatus?("No imagery sources configured")
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func addImageryFromMenu(_ sender: NSMenuItem) {
        let sources = settings.tileSources
        guard sources.indices.contains(sender.tag) else { return }
        onAddImagerySource?(sources[sender.tag].name)
    }

    @objc private func openSettings(_ sender: Any?) {
        onOpenSettings?()
    }

    @objc private func removeLayer(_ sender: Any?) {
        guard let layer = selectedLayer else { return }
        if layer.kind == .data {
            onStatus?("The data layer cannot be removed; use File > New to start a new map.")
            return
        }
        if layer.isReferenceImage {
            try? FileManager.default.removeItem(atPath: layer.referencePreviewPath)
        }
        settings.imageLayers.removeAll { $0 === layer }
        AppSettingsService.ensureDefaults(settings)
        onLayersChanged?()
        reloadLayers()
    }

    @objc private func toggleLayerVisibility(_ sender: NSButton) {
        let row = layersTable.row(for: sender)
        guard row >= 0 && row < layerRows.count else { return }
        let layer = layerRows[row]
        layer.isVisible.toggle()
        if layer.kind == .data {
            for dataLayer in session.document.dataLayers { dataLayer.isVisible = layer.isVisible }
        }
        onLayersChanged?()
        reloadLayers()
    }

    @objc private func primaryLayerClicked(_ sender: NSButton) {
        let row = layersTable.row(for: sender)
        guard row >= 0 && row < layerRows.count else { return }
        let layer = layerRows[row]
        for (index, candidate) in settings.imageLayers.enumerated() {
            candidate.isPrimary = (index == row)
        }
        settings.activeLayerId = layer.id
        if layer.kind != .data, let source = settings.getSourceForLayer(layer) {
            settings.activeSourceName = source.name
        }
        onLayersChanged?()
        reloadLayers()
    }

    @objc private func showLayerCheckChanged(_ sender: NSButton) {
        guard let layer = selectedLayer else { return }
        layer.isVisible = sender.state == .on
        if layer.kind == .data {
            for dataLayer in session.document.dataLayers { dataLayer.isVisible = layer.isVisible }
        }
        onLayersChanged?()
        reloadLayers()
    }

    @objc private func opacityChanged(_ sender: NSSlider) {
        guard let layer = selectedLayer else { return }
        let percent = Int(round(sender.doubleValue))
        layer.opacity = Double(percent) / 100.0
        if layer.kind == .data {
            for dataLayer in session.document.dataLayers { dataLayer.opacity = layer.opacity }
        }
        opacityPercentLabel.stringValue = "\(percent)%"
        onLayersChanged?()
    }

    // MARK: - Tag actions

    @objc private func deleteTagAtRow(_ sender: NSButton) {
        let row = tagsTable.row(for: sender)
        guard row >= 0 && row < tagRows.count, let feature = singleSelectedFeature else { return }
        var attributes = feature.attributes
        attributes.removeValue(forKey: tagRows[row].key)
        session.setAttributes(attributes, for: feature)
    }

    private var singleSelectedFeature: MapFeature? {
        let selected = session.selectedFeatures
        return selected.count == 1 ? selected[0] : nil
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === keyField || field === valueField {
            closeSuggestionPopups()
            return
        }
        if field.identifier?.rawValue == "tagKey" || field.identifier?.rawValue == "tagValue" {
            commitTagEdit(field)
            return
        }
        if field === presetSearchField {
            reloadPresets()
        }
    }

    // MARK: - Tag autocomplete (AutoCompleteTextBox behaviour)

    private func documentFeatures() -> [MapFeature] {
        var features: [MapFeature] = []
        for layer in session.document.dataLayers { features.append(contentsOf: layer.features) }
        return features
    }

    private func closeSuggestionPopups() {
        keySuggestionPopup.close()
        valueSuggestionPopup.close()
    }

    private var keySuggestions: [String] {
        tagAutocomplete.suggestKeys(prefix: keyField.stringValue, documentFeatures: documentFeatures())
    }

    private var valueSuggestions: [String] {
        tagAutocomplete.suggestValues(key: keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), prefix: valueField.stringValue, documentFeatures: documentFeatures())
    }

    private func updateKeySuggestions() {
        let suggestions = keySuggestions
        valueSuggestionPopup.close()
        if suggestions.isEmpty || (suggestions.count == 1 && suggestions[0] == keyField.stringValue) {
            keySuggestionPopup.close()
        } else {
            keySuggestionPopup.show(suggestions: suggestions, below: keyField)
        }
    }

    private func updateValueSuggestions() {
        let suggestions = valueSuggestions
        keySuggestionPopup.close()
        if suggestions.isEmpty || (suggestions.count == 1 && suggestions[0] == valueField.stringValue) {
            valueSuggestionPopup.close()
        } else {
            valueSuggestionPopup.show(suggestions: suggestions, below: valueField)
        }
    }

    /// Key handling for the add-tag row with suggestion popup: arrows move the highlight (wrapping),
    /// Enter/Tab accept it or fall through to the field's default action, Escape closes the popup.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let field = control as? NSTextField, field === keyField || field === valueField else { return false }
        let popup = field === keyField ? keySuggestionPopup : valueSuggestionPopup
        let otherPopup = field === keyField ? valueSuggestionPopup : keySuggestionPopup
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            if popup.isVisible { return popup.moveHighlight(by: 1) }
            let suggestions = field === keyField ? keySuggestions : valueSuggestions
            if suggestions.isEmpty || (suggestions.count == 1 && suggestions[0] == field.stringValue) { return false }
            otherPopup.close()
            popup.show(suggestions: suggestions, below: field)
            return true
        case #selector(NSResponder.moveUp(_:)):
            if popup.isVisible { return popup.moveHighlight(by: -1) }
            return false
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            if popup.isVisible {
                if popup.highlightedIndex >= 0 {
                    _ = popup.acceptHighlighted()
                    return true
                }
                popup.close()
                return false
            }
            if field === keyField {
                valueField.window?.makeFirstResponder(valueField)
                valueField.selectText(nil)
                return true
            }
            applyTag(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if popup.isVisible {
                popup.close()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func commitTagEdit(_ field: NSTextField) {
        let row = field.tag
        guard row >= 0 && row < tagRows.count, let feature = singleSelectedFeature else { return }
        let original = tagRows[row]
        var attributes = feature.attributes
        if field.identifier?.rawValue == "tagKey" {
            let newKey = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newKey.isEmpty, newKey != original.key else { return }
            attributes.removeValue(forKey: original.key)
            attributes[newKey] = original.value
        } else {
            let newValue = field.stringValue
            guard newValue != original.value else { return }
            attributes[original.key] = newValue
        }
        session.setAttributes(attributes, for: feature)
    }

    @objc private func applyTag(_ sender: Any?) {
        closeSuggestionPopups()
        guard let feature = singleSelectedFeature else { return }
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = valueField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            keyField.window?.makeFirstResponder(keyField)
            return
        }
        guard !value.isEmpty else {
            valueField.window?.makeFirstResponder(valueField)
            return
        }
        var attributes = feature.attributes
        attributes[key] = value
        session.setAttributes(attributes, for: feature)
        keyField.stringValue = ""
        valueField.stringValue = ""
        keyField.window?.makeFirstResponder(keyField)
    }

    // MARK: - Features / presets / history actions

    @objc private func searchChanged(_ sender: Any?) {
        reloadFeatures()
    }

    @objc private func clearSearch(_ sender: Any?) {
        searchField.stringValue = ""
        reloadFeatures()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField {
            reloadFeatures()
        } else if field === presetSearchField {
            reloadPresets()
        } else if field === keyField {
            updateKeySuggestions()
        } else if field === valueField {
            updateValueSuggestions()
        }
    }

    /// Focuses the feature search box (Ctrl/⌘+F).
    func focusFeatureSearch() {
        searchField.window?.makeFirstResponder(searchField)
    }

    /// Focuses the tag editor key field for the single selected feature (Ctrl/⌘+T).
    func focusTagEditor() {
        guard singleSelectedFeature != nil else {
            onStatus?("Select a single feature to edit its tags")
            return
        }
        keyField.window?.makeFirstResponder(keyField)
    }

    @objc private func toggleExpander(_ sender: NSButton) {
        if sender === presetHeaderButton {
            isPresetExpanded.toggle()
            configureExpanderHeader(presetHeaderButton, title: L10n.t("Main.Presets.Title") == "Main.Presets.Title" ? "Tag presets" : L10n.t("Main.Presets.Title"), expanded: isPresetExpanded)
            reloadPresets()
        } else if sender === historyHeaderButton {
            isHistoryExpanded.toggle()
            configureExpanderHeader(historyHeaderButton, title: L10n.t("Main.History.Title") == "Main.History.Title" ? "Command history" : L10n.t("Main.History.Title"), expanded: isHistoryExpanded)
            historyContent.isHidden = !isHistoryExpanded
            reloadHistory()
        }
    }

    @objc private func presetSelectionChanged(_ sender: Any?) {
        updatePresetSummary()
    }

    @objc private func applySelectedPreset(_ sender: Any?) {
        guard let preset = selectedPreset else { return }
        onApplyPreset?(preset)
    }

    @objc private func pinSelectedPreset(_ sender: Any?) {
        guard let preset = selectedPreset else { return }
        onPinPreset?(preset)
    }

    /// Header "Modify preset..." button: opens the apply dialog for the selected preset.
    @objc private func modifyPresetClicked(_ sender: Any?) {
        guard let preset = selectedPreset else { return }
        onApplyPreset?(preset)
    }

    @objc private func restoreHistory(_ sender: Any?) {
        let row = historyTable.selectedRow
        guard row >= 0 && row < historyRows.count else { return }
        // Number of applied entries after restoring this history row.
        let target = historyRows[0...row].filter { $0.isApplied }.count
        session.commandStack.restoreHistory(appliedCount: target, in: session.document)
        session.notifySelectionChangedPublic()
        onStatus?("Restored history state")
    }

    // MARK: - Table data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === layersTable { return layerRows.count }
        if tableView === featuresTable { return featureRows.count }
        if tableView === tagsTable { return tagRows.count }
        return historyRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === layersTable {
            return layerCell(row: row)
        }
        if tableView === historyTable {
            let identifier = NSUserInterfaceItemIdentifier("historyCell")
            let cell = makeTextCell(tableView, identifier: identifier, font: NSFont.systemFont(ofSize: 11))
            let entry = historyRows[row]
            cell.textField?.stringValue = (entry.isApplied ? "☑  " : "☐  ") + entry.title
            cell.textField?.textColor = entry.isApplied ? ThemeUI.text : ThemeUI.mutedText
            return cell
        }
        if tableView === featuresTable {
            let column = tableColumn?.identifier.rawValue ?? ""
            let feature = featureRows[row]
            let identifier = NSUserInterfaceItemIdentifier("feat-" + column)
            if column == "hidden" {
                let cell: NSTableCellView
                if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                    cell = reused
                } else {
                    cell = NSTableCellView()
                    cell.identifier = identifier
                    let button = NSButton(checkboxWithTitle: "", target: nil, action: nil)
                    button.isEnabled = false
                    button.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(button)
                    NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: cell.centerXAnchor), button.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
                }
                (cell.subviews.first as? NSButton)?.state = feature.isHidden ? .on : .off
                return cell
            }
            let cell = makeTextCell(tableView, identifier: identifier, font: NSFont.systemFont(ofSize: 11))
            if column == "type" {
                cell.textField?.stringValue = geometryTypeName(feature.geometryType)
            } else {
                cell.textField?.stringValue = feature.id
            }
            cell.textField?.textColor = feature.isHidden ? ThemeUI.mutedText : ThemeUI.text
            return cell
        }
        // Tags table: editable key / value + delete button.
        let column = tableColumn?.identifier.rawValue ?? ""
        let tag = tagRows[row]
        if column == "delete" {
            let identifier = NSUserInterfaceItemIdentifier("tagDelete")
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView { return reused }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let button = NSButton()
            button.isBordered = false
            button.image = LucideIcon.image("trash-2", size: 13)
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(deleteTagAtRow(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(button)
            NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: cell.centerXAnchor), button.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        let identifier = NSUserInterfaceItemIdentifier("tagField-" + column)
        let cell: NSTableCellView
        let field: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView, let existing = reused.textField {
            cell = reused
            field = existing
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            field = NSTextField()
            field.isBordered = false
            field.drawsBackground = false
            field.isEditable = true
            field.isSelectable = true
            field.font = NSFont.systemFont(ofSize: 11, weight: column == "key" ? .medium : .regular)
            field.textColor = ThemeUI.text
            field.lineBreakMode = .byTruncatingTail
            field.translatesAutoresizingMaskIntoConstraints = false
            field.delegate = self
            field.identifier = NSUserInterfaceItemIdentifier(column == "key" ? "tagKey" : "tagValue")
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        field.tag = row
        field.stringValue = column == "key" ? tag.key : tag.value
        field.isEnabled = singleSelectedFeature != nil
        return cell
    }

    private func layerCell(row: Int) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("layerCell")
        let cell: LayerRowCell
        if let reused = layersTable.makeView(withIdentifier: identifier, owner: self) as? LayerRowCell {
            cell = reused
        } else {
            cell = LayerRowCell()
            cell.identifier = identifier
            cell.grip.image = LucideIcon.image("grip-vertical", size: 15)
            cell.grip.toolTip = L10n.t("Main.Tooltip.DragSort") == "Main.Tooltip.DragSort" ? "Drag to reorder" : L10n.t("Main.Tooltip.DragSort")
            cell.primary.setButtonType(.radio)
            cell.primary.title = ""
            cell.primary.target = self
            cell.primary.action = #selector(primaryLayerClicked(_:))
            cell.primary.toolTip = L10n.t("Main.Tooltip.PrimaryLayer") == "Main.Tooltip.PrimaryLayer" ? "Primary layer" : L10n.t("Main.Tooltip.PrimaryLayer")
            cell.visibility.bezelStyle = .rounded
            cell.visibility.controlSize = .small
            cell.visibility.font = NSFont.systemFont(ofSize: 11)
            cell.visibility.target = self
            cell.visibility.action = #selector(toggleLayerVisibility(_:))
        }
        let layer = layerRows[row]
        cell.grip.image = LucideIcon.image("grip-vertical", size: 15)
        cell.primary.state = layer.isPrimary ? .on : .off
        cell.visibility.title = layer.visibilityLabel
        cell.name.stringValue = layer.name
        cell.name.textColor = layer.isVisible ? ThemeUI.text : ThemeUI.mutedText
        cell.kind.stringValue = layer.kindLabel
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        if table === layersTable {
            guard !isReloadingLayers else { return }
            guard let layer = selectedLayer else { return }
            updateLayerOptions(for: layer)
            // Selecting a layer makes it the primary active layer.
            for candidate in settings.imageLayers { candidate.isPrimary = (candidate === layer) }
            settings.activeLayerId = layer.id
            if layer.kind != .data, let source = settings.getSourceForLayer(layer) {
                settings.activeSourceName = source.name
            }
            onLayersChanged?()
            reloadLayers()
        } else if table === featuresTable {
            guard !isSyncingSelection else { return }
            let selected = featuresTable.selectedRowIndexes.compactMap { $0 < featureRows.count ? featureRows[$0] : nil }
            isSyncingSelection = true
            session.selectOnly(selected)
            isSyncingSelection = false
            reloadTags()
            onSessionSelectionChanged?()
        }
    }
}

/// One row of the Layers list: grip, primary radio, visibility button, name and kind label.
private final class LayerRowCell: NSTableCellView {
    let grip = NSImageView()
    let primary = NSButton()
    let visibility = NSButton()
    let name = NSTextField.label("", size: 12)
    let kind = NSTextField.label("", size: 11, color: ThemeUI.mutedText)

    init() {
        super.init(frame: .zero)
        for view in [grip, visibility, name, kind] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false }
        primary.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grip)
        addSubview(primary)
        addSubview(visibility)
        addSubview(name)
        addSubview(kind)
        NSLayoutConstraint.activate([
            grip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            grip.centerYAnchor.constraint(equalTo: centerYAnchor),
            grip.widthAnchor.constraint(equalToConstant: 16),
            primary.leadingAnchor.constraint(equalTo: grip.trailingAnchor, constant: 2),
            primary.centerYAnchor.constraint(equalTo: centerYAnchor),
            primary.widthAnchor.constraint(equalToConstant: 16),
            visibility.leadingAnchor.constraint(equalTo: primary.trailingAnchor, constant: 4),
            visibility.centerYAnchor.constraint(equalTo: centerYAnchor),
            visibility.widthAnchor.constraint(greaterThanOrEqualToConstant: 46),
            name.leadingAnchor.constraint(equalTo: visibility.trailingAnchor, constant: 6),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            kind.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            kind.centerYAnchor.constraint(equalTo: centerYAnchor),
            kind.widthAnchor.constraint(lessThanOrEqualToConstant: 64),
            name.trailingAnchor.constraint(lessThanOrEqualTo: kind.leadingAnchor, constant: -4),
        ])
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        kind.setContentCompressionResistancePriority(.required, for: .horizontal)
        kind.alignment = .right
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
