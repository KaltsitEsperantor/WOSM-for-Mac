import AppKit
import WOSMCore

/// Replica of the original `OsmAccountsWindow`: lists accounts and edits their metadata,
/// authentication method (user name/password or OAuth 2.0), credentials (Keychain), API URL,
/// OAuth application settings, with Validate / Save / Activate / Delete / Authorize actions.
final class OsmAccountsController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let store: OsmAccountStore

    private let table = NSTableView()
    private var accounts: [OsmAccount] = []
    private var credentialPresence: [String: Bool] = [:]
    private var editingAccount: OsmAccount?

    private let displayNameField = NSTextField()
    private let methodPopup = NSPopUpButton()
    private let userNameLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let userNameField = NSTextField()
    private let apiBaseUrlField = NSTextField()
    private let credentialLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let passwordField = NSSecureTextField()
    private let oauthPanel = NSView()
    private let authorizeButton = NSButton()
    private let cancelAuthorizationButton = NSButton()
    private let oauthStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let advancedButton = NSButton()
    private let advancedContent = NSView()
    private let clientIdField = NSTextField()
    private let hasSecretCheckbox = NSButton()
    private let secretLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let clientSecretField = NSSecureTextField()
    private let redirectUriField = NSTextField()
    private let portField = NSTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    private let formContainer = NSView()
    private var isAuthorizing = false
    private var isAdvancedExpanded = false
    private var oauthService: OAuth20Service?

    init(store: OsmAccountStore) {
        self.store = store
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.t("Osm.Accounts.Title")
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        refreshAccounts(selectId: nil)
        newAccount()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - UI

    private func label(_ key: String, fallback: String? = nil) -> NSTextField {
        let text = L10n.t(key)
        return NSTextField.label(text == key ? (fallback ?? key) : text, size: 11, color: ThemeUI.mutedText)
    }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        // Accounts table.
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = ThemeUI.surface
        let columns: [(String, String, CGFloat)] = [
            ("current", L10n.t("Osm.Accounts.Current"), 50),
            ("name", L10n.t("Osm.Accounts.DisplayName"), 150),
            ("platform", L10n.t("Osm.Accounts.Platform"), 110),
            ("auth", L10n.t("Osm.Accounts.AuthMethod"), 130),
            ("url", L10n.t("Osm.Accounts.ApiBaseUrl"), 230),
            ("credential", L10n.t("Osm.Accounts.Credential"), 80),
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        root.addSubview(scroll)

        // Form.
        formContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(formContainer)

        func labeledRow(_ title: NSTextField, _ control: NSView, labelWidth: CGFloat = 150) -> NSStackView {
            title.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
            control.translatesAutoresizingMaskIntoConstraints = false
            let row = NSStackView(views: [title, control])
            row.orientation = .horizontal
            row.spacing = 8
            row.alignment = .centerY
            row.translatesAutoresizingMaskIntoConstraints = false
            return row
        }
        for field in [displayNameField, userNameField, apiBaseUrlField, passwordField, clientIdField, clientSecretField, redirectUriField, portField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.systemFont(ofSize: 12)
            field.delegate = self
            field.isAutomaticTextCompletionEnabled = false
        }
        methodPopup.translatesAutoresizingMaskIntoConstraints = false
        methodPopup.addItems(withTitles: [L10n.t("Osm.Accounts.BasicPassword"), "OAuth 2.0"])
        methodPopup.target = self
        methodPopup.action = #selector(methodChanged(_:))

        userNameLabel.stringValue = L10n.t("Osm.Accounts.UserName")
        let displayRow = labeledRow(label("Osm.Accounts.DisplayName"), displayNameField)
        let methodRow = labeledRow(label("Osm.Accounts.AuthMethod"), methodPopup)
        let userRow = labeledRow(userNameLabel, userNameField)
        let apiRow = labeledRow(label("Osm.Accounts.ApiBaseUrl"), apiBaseUrlField)
        let passwordRow = labeledRow(credentialLabel, passwordField)

        // OAuth panel.
        oauthPanel.translatesAutoresizingMaskIntoConstraints = false
        authorizeButton.title = L10n.t("Osm.Accounts.AuthorizeNow")
        authorizeButton.bezelStyle = .rounded
        authorizeButton.target = self
        authorizeButton.action = #selector(authorizeClicked(_:))
        authorizeButton.translatesAutoresizingMaskIntoConstraints = false
        cancelAuthorizationButton.title = L10n.t("Common.Cancel")
        cancelAuthorizationButton.bezelStyle = .rounded
        cancelAuthorizationButton.target = self
        cancelAuthorizationButton.action = #selector(cancelAuthorizationClicked(_:))
        cancelAuthorizationButton.isHidden = true
        cancelAuthorizationButton.translatesAutoresizingMaskIntoConstraints = false
        oauthStatusLabel.font = NSFont.systemFont(ofSize: 11)
        oauthStatusLabel.textColor = ThemeUI.mutedText
        oauthStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        oauthStatusLabel.maximumNumberOfLines = 0
        advancedButton.isBordered = false
        advancedButton.title = L10n.t("Osm.Accounts.AdvancedSettings")
        advancedButton.font = NSFont.systemFont(ofSize: 11)
        advancedButton.alignment = .left
        advancedButton.image = LucideIcon.image("chevron-right", size: 12)
        advancedButton.imagePosition = .imageLeading
        advancedButton.target = self
        advancedButton.action = #selector(toggleAdvanced(_:))
        advancedButton.translatesAutoresizingMaskIntoConstraints = false
        advancedContent.translatesAutoresizingMaskIntoConstraints = false
        advancedContent.isHidden = true
        let hint = NSTextField(wrappingLabelWithString: L10n.t("Osm.Accounts.OAuthHint"))
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = ThemeUI.mutedText
        hint.translatesAutoresizingMaskIntoConstraints = false
        hasSecretCheckbox.title = L10n.t("Osm.Accounts.ClientSecretToggle")
        hasSecretCheckbox.setButtonType(.switch)
        hasSecretCheckbox.font = NSFont.systemFont(ofSize: 11)
        hasSecretCheckbox.target = self
        hasSecretCheckbox.action = #selector(hasSecretChanged(_:))
        hasSecretCheckbox.translatesAutoresizingMaskIntoConstraints = false
        let clientIdRow = labeledRow(label("Osm.Accounts.ClientId"), clientIdField, labelWidth: 130)
        let secretRow = labeledRow(secretLabel, clientSecretField, labelWidth: 130)
        let redirectRow = labeledRow(label("Osm.Accounts.RedirectUri"), redirectUriField, labelWidth: 130)
        let portRow = labeledRow(label("Osm.Accounts.LocalPort"), portField, labelWidth: 130)
        let advancedStack = NSStackView(views: [hint, hasSecretCheckbox, clientIdRow, secretRow, redirectRow, portRow])
        advancedStack.orientation = .vertical
        advancedStack.alignment = .leading
        advancedStack.spacing = 5
        advancedStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [advancedStack] as [NSView] {
            advancedContent.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: advancedContent.topAnchor),
                view.leadingAnchor.constraint(equalTo: advancedContent.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: advancedContent.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: advancedContent.bottomAnchor),
            ])
        }
        for v in [authorizeButton, cancelAuthorizationButton, oauthStatusLabel, advancedButton, advancedContent] as [NSView] {
            oauthPanel.addSubview(v)
        }
        NSLayoutConstraint.activate([
            authorizeButton.topAnchor.constraint(equalTo: oauthPanel.topAnchor),
            authorizeButton.leadingAnchor.constraint(equalTo: oauthPanel.leadingAnchor),
            cancelAuthorizationButton.centerYAnchor.constraint(equalTo: authorizeButton.centerYAnchor),
            cancelAuthorizationButton.leadingAnchor.constraint(equalTo: authorizeButton.trailingAnchor, constant: 6),
            oauthStatusLabel.topAnchor.constraint(equalTo: authorizeButton.bottomAnchor, constant: 4),
            oauthStatusLabel.leadingAnchor.constraint(equalTo: oauthPanel.leadingAnchor),
            oauthStatusLabel.trailingAnchor.constraint(lessThanOrEqualTo: oauthPanel.trailingAnchor),
            oauthStatusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            advancedButton.topAnchor.constraint(equalTo: oauthStatusLabel.bottomAnchor, constant: 2),
            advancedButton.leadingAnchor.constraint(equalTo: oauthPanel.leadingAnchor),
            advancedContent.topAnchor.constraint(equalTo: advancedButton.bottomAnchor, constant: 2),
            advancedContent.leadingAnchor.constraint(equalTo: oauthPanel.leadingAnchor),
            advancedContent.trailingAnchor.constraint(equalTo: oauthPanel.trailingAnchor),
            advancedContent.bottomAnchor.constraint(equalTo: oauthPanel.bottomAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            clientIdField.widthAnchor.constraint(equalToConstant: 360),
            clientSecretField.widthAnchor.constraint(equalToConstant: 360),
            redirectUriField.widthAnchor.constraint(equalToConstant: 360),
            portField.widthAnchor.constraint(equalToConstant: 80),
        ])

        let formStack = NSStackView(views: [displayRow, methodRow, userRow, apiRow, passwordRow, oauthPanel])
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 7
        formStack.detachesHiddenViews = true
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formContainer.addSubview(formStack)
        NSLayoutConstraint.activate([
            formStack.topAnchor.constraint(equalTo: formContainer.topAnchor),
            formStack.leadingAnchor.constraint(equalTo: formContainer.leadingAnchor),
            formStack.trailingAnchor.constraint(equalTo: formContainer.trailingAnchor),
            formStack.bottomAnchor.constraint(lessThanOrEqualTo: formContainer.bottomAnchor),
            displayRow.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            methodRow.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            userRow.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            apiRow.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            passwordRow.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            oauthPanel.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            displayNameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            apiBaseUrlField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            userNameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            passwordField.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
        ])

        // Footer.
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = ThemeUI.mutedText
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.maximumNumberOfLines = 2
        let addButton = NSButton.pushButton(L10n.t("Common.Add"), target: self, action: #selector(newClicked(_:)))
        let testButton = NSButton.pushButton(L10n.t("Osm.Accounts.Test"), target: self, action: #selector(testClicked(_:)))
        let saveButton = NSButton.pushButton(L10n.t("Common.Save"), target: self, action: #selector(saveClicked(_:)))
        let activateButton = NSButton.pushButton(L10n.t("Osm.Accounts.Activate"), target: self, action: #selector(activateClicked(_:)))
        let deleteButton = NSButton.pushButton(L10n.t("Common.Delete"), target: self, action: #selector(deleteClicked(_:)))
        let closeButton = NSButton.pushButton(L10n.t("Common.Close"), target: self, action: #selector(closeClicked(_:)))
        closeButton.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [addButton, testButton, saveButton, activateButton, deleteButton, closeButton])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        buttons.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusLabel)
        root.addSubview(buttons)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.heightAnchor.constraint(equalToConstant: 150),
            formContainer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            formContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            formContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            formContainer.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -10),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
    }

    // MARK: - Loading form

    private func refreshAccounts(selectId: String?) {
        do {
            accounts = try store.load()
        } catch {
            accounts = []
            showError(error)
        }
        credentialPresence = [:]
        for account in accounts {
            credentialPresence[account.id] = store.hasCredential(account)
        }
        table.reloadData()
        if let selectId = selectId, let row = accounts.firstIndex(where: { $0.id == selectId }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    private func newAccount() {
        editingAccount = nil
        table.deselectAll(nil)
        displayNameField.stringValue = ""
        methodPopup.selectItem(at: 0)
        userNameField.stringValue = ""
        apiBaseUrlField.stringValue = OsmAccountStore.defaultApiBaseUrl
        passwordField.stringValue = ""
        statusLabel.stringValue = ""
        oauthStatusLabel.stringValue = ""
        loadOAuthConfig(OsmAccount())
        updateCredentialFields()
        window?.makeFirstResponder(displayNameField)
    }

    private func loadForm(_ account: OsmAccount) {
        editingAccount = account
        displayNameField.stringValue = account.displayName
        methodPopup.selectItem(at: account.authenticationMethod == .oauth2 ? 1 : 0)
        userNameField.stringValue = account.userName
        apiBaseUrlField.stringValue = account.apiBaseUrl
        passwordField.stringValue = ""
        statusLabel.stringValue = ""
        oauthStatusLabel.stringValue = ""
        loadOAuthConfig(account)
        updateCredentialFields()
    }

    private func loadOAuthConfig(_ account: OsmAccount) {
        clientIdField.stringValue = account.oauthClientId
        let hasSecret = !account.oauthClientSecret.isEmpty
        hasSecretCheckbox.state = hasSecret ? .on : .off
        clientSecretField.stringValue = hasSecret ? account.oauthClientSecret : ""
        redirectUriField.stringValue = account.oauthRedirectUri
        portField.stringValue = String(account.oauthPort)
        updateSecretFieldVisibility()
    }

    private func updateCredentialFields() {
        let isOAuth = methodPopup.indexOfSelectedItem == 1
        userNameField.isEnabled = !isOAuth
        userNameLabel.textColor = isOAuth ? ThemeUI.mutedText.withAlphaComponent(0.55) : ThemeUI.mutedText
        credentialLabel.stringValue = isOAuth ? L10n.t("Osm.Accounts.Authorization") : L10n.t("Osm.Accounts.Password")
        passwordField.isHidden = isOAuth
        passwordField.isEnabled = !isOAuth && !isAuthorizing
        oauthPanel.isHidden = !isOAuth
    }

    private func updateSecretFieldVisibility() {
        let on = hasSecretCheckbox.state == .on
        secretLabel.isHidden = !on
        clientSecretField.isHidden = !on
        if !on { clientSecretField.stringValue = "" }
    }

    private func setFormEnabled(_ enabled: Bool) {
        for control in [displayNameField, methodPopup, userNameField, apiBaseUrlField, passwordField, clientIdField, clientSecretField, redirectUriField, portField] as [NSControl] {
            control.isEnabled = enabled
        }
        if enabled { updateCredentialFields() }
    }

    private func setAuthorizingState(_ authorizing: Bool) {
        isAuthorizing = authorizing
        authorizeButton.isEnabled = !authorizing
        authorizeButton.isHidden = authorizing
        cancelAuthorizationButton.isHidden = !authorizing
        table.isEnabled = !authorizing
        for control in [displayNameField, methodPopup, userNameField, apiBaseUrlField, passwordField, advancedButton, clientIdField, hasSecretCheckbox, clientSecretField, redirectUriField, portField] as [NSControl] {
            control.isEnabled = !authorizing
        }
        if !authorizing { updateCredentialFields() }
    }

    // MARK: - Build / actions

    private func buildAccount() throws -> OsmAccount {
        var account = editingAccount ?? OsmAccount()
        if editingAccount == nil { account.id = MapFeature.newId() }
        let method: OsmAuthenticationMethod = methodPopup.indexOfSelectedItem == 1 ? .oauth2 : .basicPassword
        account.authenticationMethod = method
        account.displayName = displayNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        account.apiBaseUrl = apiBaseUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        account.userName = method == .basicPassword ? userNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        account.oauthClientId = clientIdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        account.oauthClientSecret = hasSecretCheckbox.state == .on ? clientSecretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        account.oauthRedirectUri = redirectUriField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        account.oauthPort = Int(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? OAuth20Service.defaultPort
        account.isActive = editingAccount?.isActive ?? false
        try OsmAccountStore.validate(account)
        return account
    }

    private func showError(_ error: Error) {
        statusLabel.stringValue = error.localizedDescription
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("Osm.Accounts.DialogTitle")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.t("Common.Close"))
        alert.runModal()
    }

    @objc private func methodChanged(_ sender: Any?) {
        updateCredentialFields()
    }

    @objc private func hasSecretChanged(_ sender: Any?) {
        updateSecretFieldVisibility()
    }

    @objc private func toggleAdvanced(_ sender: Any?) {
        isAdvancedExpanded.toggle()
        advancedContent.isHidden = !isAdvancedExpanded
        advancedButton.image = LucideIcon.image(isAdvancedExpanded ? "chevron-down" : "chevron-right", size: 12)
    }

    @objc private func newClicked(_ sender: Any?) {
        newAccount()
    }

    @objc private func closeClicked(_ sender: Any?) {
        if let window = window {
            if let parent = window.sheetParent { parent.endSheet(window) } else { window.orderOut(nil) }
        }
    }

    @objc private func saveClicked(_ sender: Any?) {
        do {
            let account = try buildAccount()
            let entered = passwordField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : passwordField.stringValue
            try store.saveAccount(account, secret: entered)
            editingAccount = account
            passwordField.stringValue = ""
            refreshAccounts(selectId: account.id)
            loadForm(account)
            statusLabel.stringValue = L10n.t("Osm.Accounts.SavedStatus")
        } catch {
            showError(error)
        }
    }

    @objc private func activateClicked(_ sender: Any?) {
        guard table.selectedRow >= 0, table.selectedRow < accounts.count else { return }
        let account = accounts[table.selectedRow]
        do {
            try store.setActive(account.id)
            refreshAccounts(selectId: account.id)
            loadForm(accounts.first { $0.id == account.id } ?? account)
        } catch {
            showError(error)
        }
    }

    @objc private func deleteClicked(_ sender: Any?) {
        guard table.selectedRow >= 0, table.selectedRow < accounts.count else { return }
        let account = accounts[table.selectedRow]
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("Osm.Accounts.DeleteTitle")
        alert.informativeText = OSMMessageFormat.format(L10n.t("Osm.Accounts.DeleteConfirm"), [account.displayName])
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "No")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.delete(account.id)
            refreshAccounts(selectId: nil)
            newAccount()
        } catch {
            showError(error)
        }
    }

    @objc private func testClicked(_ sender: Any?) {
        do {
            let account = try buildAccount()
            let entered = passwordField.stringValue
            var credential: OsmAccountCredential?
            if !entered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                credential = OsmAccountCredential(method: account.authenticationMethod, userName: account.authenticationMethod == .basicPassword ? account.userName : account.displayName, secret: entered)
            } else if let editing = editingAccount, editing.authenticationMethod == account.authenticationMethod, editing.userName == account.userName || account.authenticationMethod == .oauth2 {
                credential = store.getCredential(editing)
            }
            guard let resolved = credential else {
                throw OsmApiError.invalidData(account.authenticationMethod == .oauth2 ? L10n.t("Osm.Accounts.AuthorizeFirst") : L10n.t("Osm.Accounts.PasswordRequired"))
            }
            self.setFormEnabled(false)
            statusLabel.stringValue = ""
            OsmApiClient.getUserDisplayName(apiBaseUrl: account.apiBaseUrl, credential: resolved) { [weak self] result in
                guard let self = self else { return }
                self.setFormEnabled(true)
                switch result {
                case .success(let displayName):
                    self.statusLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Accounts.TestSucceeded"), [displayName])
                case .failure(let error):
                    self.showError(error)
                }
            }
        } catch {
            showError(error)
        }
    }

    @objc private func cancelAuthorizationClicked(_ sender: Any?) {
        oauthService?.cancel()
    }

    @objc private func authorizeClicked(_ sender: Any?) {
        do {
            let account = try buildAccount()
            guard !account.oauthClientId.isEmpty else {
                throw OsmAuthError.missingClientId
            }
            let request = OAuth20Service.AuthorizationRequest(
                clientId: account.oauthClientId, clientSecret: account.oauthClientSecret,
                redirectUri: account.oauthRedirectUri, port: account.oauthPort,
                scopes: OAuth20Service.defaultScopes)
            let service = OAuth20Service()
            oauthService = service
            setAuthorizingState(true)
            oauthStatusLabel.stringValue = L10n.t("Osm.Accounts.Authorizing")
            statusLabel.stringValue = ""
            service.signIn(account: account, request: request) { [weak self] result in
                guard let self = self else { return }
                self.oauthService = nil
                self.setAuthorizingState(false)
                switch result {
                case .success(let auth):
                    var saved = account
                    if saved.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        saved.displayName = auth.displayName
                        self.displayNameField.stringValue = saved.displayName
                    }
                    do {
                        try self.store.saveAccount(saved, secret: auth.accessToken)
                        self.editingAccount = saved
                        self.refreshAccounts(selectId: saved.id)
                        self.loadForm(saved)
                        let message = OSMMessageFormat.format(L10n.t("Osm.Accounts.AuthorizeSucceeded"), [auth.displayName])
                        self.oauthStatusLabel.stringValue = message
                        self.statusLabel.stringValue = message
                    } catch {
                        self.oauthStatusLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Accounts.AuthorizeFailed"), [error.localizedDescription])
                        self.showError(error)
                    }
                case .failure(let error):
                    if case OsmAuthError.cancelled = error {
                        self.oauthStatusLabel.stringValue = L10n.t("Osm.Accounts.AuthorizeCancelled")
                    } else {
                        self.oauthStatusLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Accounts.AuthorizeFailed"), [error.localizedDescription])
                        self.showError(error)
                    }
                }
            }
        } catch {
            showError(error)
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { accounts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < accounts.count, let columnId = tableColumn?.identifier.rawValue else { return nil }
        let account = accounts[row]
        let identifier = NSUserInterfaceItemIdentifier("acc-" + columnId)
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.font = NSFont.systemFont(ofSize: 11)
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        var text = ""
        var color = ThemeUI.text
        switch columnId {
        case "current": text = account.isActive ? "*" : ""; color = ThemeUI.accent
        case "name": text = account.displayName
        case "platform": text = "OpenStreetMap"
        case "auth": text = OsmAuthenticationMethodDisplay.name(account.authenticationMethod)
        case "url": text = account.apiBaseUrl
        case "credential":
            text = credentialPresence[account.id] == true ? L10n.t("Osm.Accounts.Saved") : L10n.t("Osm.Accounts.NotSaved")
            color = ThemeUI.mutedText
        default: break
        }
        cell.textField?.stringValue = text
        cell.textField?.textColor = color
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < accounts.count else { return }
        loadForm(accounts[row])
    }

    func controlTextDidChange(_ obj: Notification) {
        // Keep validation state live; no extra work needed here.
    }
}
