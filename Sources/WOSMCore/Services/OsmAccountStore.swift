import Foundation
import WOSMNative

public enum OsmAuthenticationMethod: Int, Codable {
    case oauth2 = 0
    case basicPassword = 1
}

public enum OsmAuthenticationMethodDisplay {
    public static func name(_ method: OsmAuthenticationMethod) -> String {
        switch method {
        case .basicPassword: return L10n.t("Osm.Accounts.BasicPassword")
        case .oauth2: return "OAuth 2.0"
        }
    }
}

/// Persisted OSM account metadata (`osm.accounts.json`, PascalCase schema shared with the
/// original Windows application). Secrets are never stored in this file.
public struct OsmAccount: Codable, Equatable {
    public var id: String
    public var displayName: String
    public var apiBaseUrl: String
    public var authenticationMethod: OsmAuthenticationMethod
    public var userName: String
    public var isActive: Bool
    public var oauthClientId: String
    public var oauthClientSecret: String
    public var oauthRedirectUri: String
    public var oauthPort: Int

    public init() {
        id = MapFeature.newId()
        displayName = ""
        apiBaseUrl = OsmApiClient.defaultApiBaseUrl
        authenticationMethod = .oauth2
        userName = ""
        isActive = false
        oauthClientId = OAuth20Service.defaultClientId
        oauthClientSecret = ""
        oauthRedirectUri = OAuth20Service.defaultRedirectUri
        oauthPort = OAuth20Service.defaultPort
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id", displayName = "DisplayName", apiBaseUrl = "ApiBaseUrl",
             authenticationMethod = "AuthenticationMethod", userName = "UserName", isActive = "IsActive",
             oauthClientId = "OAuthClientId", oauthClientSecret = "OAuthClientSecret",
             oauthRedirectUri = "OAuthRedirectUri", oauthPort = "OAuthPort"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? MapFeature.newId()
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        apiBaseUrl = try c.decodeIfPresent(String.self, forKey: .apiBaseUrl) ?? OsmApiClient.defaultApiBaseUrl
        let methodRaw = try c.decodeIfPresent(Int.self, forKey: .authenticationMethod) ?? 0
        authenticationMethod = OsmAuthenticationMethod(rawValue: methodRaw) ?? .oauth2
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? ""
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        oauthClientId = try c.decodeIfPresent(String.self, forKey: .oauthClientId) ?? OAuth20Service.defaultClientId
        oauthClientSecret = try c.decodeIfPresent(String.self, forKey: .oauthClientSecret) ?? ""
        oauthRedirectUri = try c.decodeIfPresent(String.self, forKey: .oauthRedirectUri) ?? OAuth20Service.defaultRedirectUri
        oauthPort = try c.decodeIfPresent(Int.self, forKey: .oauthPort) ?? OAuth20Service.defaultPort
    }
}

/// Authentication credential applied to OSM API requests.
public struct OsmAccountCredential: Equatable {
    public var method: OsmAuthenticationMethod
    public var userName: String
    public var secret: String

    public init(method: OsmAuthenticationMethod, userName: String, secret: String) {
        self.method = method
        self.userName = userName
        self.secret = secret
    }

    /// Applies the credential to `request` as an Authorization header.
    public func apply(to request: inout URLRequest) throws {
        switch method {
        case .oauth2:
            let token = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                throw OsmApiError.invalidData(L10n.t("Osm.Auth.MissingToken"))
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .basicPassword:
            guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw OsmApiError.invalidData(L10n.t("Osm.Auth.MissingPassword"))
            }
            guard !userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw OsmApiError.invalidData(L10n.t("Osm.Auth.MissingUserName"))
            }
            let encoded = Data("\(userName):\(secret)".utf8).base64EncodedString()
            request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
    }
}

/// Secret storage abstraction (Keychain on macOS).
public protocol OsmCredentialStore {
    func get(target: String) -> String?
    @discardableResult func set(target: String, value: String, label: String?) -> Bool
    @discardableResult func delete(target: String) -> Bool
}

/// Stores OSM secrets as generic-password Keychain items (service "WOSM.OSM").
public final class KeychainCredentialStore: OsmCredentialStore {
    public static let service = "WOSM.OSM"
    private let service: String

    public init(service: String = KeychainCredentialStore.service) {
        self.service = service
    }

    public func get(target: String) -> String? {
        WOSMKeychainGet(service, target)
    }

    @discardableResult
    public func set(target: String, value: String, label: String?) -> Bool {
        WOSMKeychainSet(service, target, value, label)
    }

    @discardableResult
    public func delete(target: String) -> Bool {
        WOSMKeychainDelete(service, target)
    }
}

/// In-memory credential store (used by tests and as a fallback when Keychain is unavailable).
public final class MemoryCredentialStore: OsmCredentialStore {
    private var values: [String: String] = [:]

    public init() {}

    public func get(target: String) -> String? { values[target] }

    @discardableResult
    public func set(target: String, value: String, label: String?) -> Bool {
        values[target] = value
        return true
    }

    @discardableResult
    public func delete(target: String) -> Bool {
        values.removeValue(forKey: target)
        return true
    }
}

/// Manages the OSM account list (`osm.accounts.json`) and their keychain credentials.
public final class OsmAccountStore {
    public static let defaultApiBaseUrl = "https://api.openstreetmap.org/"
    public let fileURL: URL
    public let credentialStore: OsmCredentialStore

    public init(fileURL: URL = AppPaths.osmAccountsFile, credentialStore: OsmCredentialStore = KeychainCredentialStore()) {
        self.fileURL = fileURL
        self.credentialStore = credentialStore
    }

    public static func credentialTarget(for accountId: String) -> String {
        "WPF-OpenStreetmap-Editor/OSM/\(accountId)"
    }

    // MARK: Persistence

    public func load() throws -> [OsmAccount] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: fileURL)
            var accounts = try JSONDecoder().decode([OsmAccount].self, from: data)
            ensureSingleActive(&accounts)
            return accounts
        } catch {
            throw OsmApiError.invalidData("无法读取 OSM 账号配置。")
        }
    }

    public func saveAccounts(_ accounts: [OsmAccount]) throws {
        try AtomicFile.write(try AppSettingsService.encodePretty(accounts), to: fileURL, permissions: 0o600)
    }

    public func ensureSingleActive(_ accounts: inout [OsmAccount]) {
        guard !accounts.isEmpty else { return }
        let activeIndex = accounts.firstIndex(where: { $0.isActive }) ?? 0
        for index in accounts.indices {
            accounts[index].isActive = (index == activeIndex)
        }
    }

    // MARK: Validation

    public static func validate(_ account: OsmAccount) throws {
        let name = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else {
            throw OsmApiError.invalidData("账号名称长度必须为 1-100 个字符。")
        }
        guard account.authenticationMethod == .oauth2 || account.authenticationMethod == .basicPassword else {
            throw OsmApiError.invalidData("OSM 认证方式无效。")
        }
        if account.authenticationMethod == .basicPassword {
            let user = account.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty, user.count <= 100 else {
                throw OsmApiError.invalidData("OSM 用户名长度必须为 1-100 个字符。")
            }
        }
        guard let url = URL(string: account.apiBaseUrl), let scheme = url.scheme?.lowercased(), url.host != nil else {
            throw OsmApiError.invalidData("OSM API 地址必须使用 HTTPS；本机测试地址可以使用 HTTP。")
        }
        let loopback = isLoopbackHost(url.host ?? "")
        if !(scheme == "https" || (scheme == "http" && loopback)) {
            throw OsmApiError.invalidData("OSM API 地址必须使用 HTTPS；本机测试地址可以使用 HTTP。")
        }
        if account.authenticationMethod == .oauth2 {
            guard (1...65535).contains(account.oauthPort) else {
                throw OsmApiError.invalidData("OAuth 本地端口必须在 1-65535 之间。")
            }
            let redirect = account.oauthRedirectUri.trimmingCharacters(in: .whitespacesAndNewlines)
            if !redirect.isEmpty {
                guard let redirectURL = URL(string: redirect), let redirectScheme = redirectURL.scheme?.lowercased(),
                      redirectScheme == "http" || redirectScheme == "https", let host = redirectURL.host, isLoopbackHost(host) else {
                    throw OsmApiError.invalidData("OAuth 重定向地址必须是本机回环地址。")
                }
            }
        }
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]"
    }

    // MARK: Mutations

    public func saveAccount(_ account: OsmAccount, secret: String?) throws {
        try OsmAccountStore.validate(account)
        var accounts = try load()
        let existing = accounts.first { $0.id == account.id }
        var stored = account
        if stored.isActive || accounts.isEmpty {
            for index in accounts.indices { accounts[index].isActive = false }
            stored.isActive = true
        }
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = stored
        } else {
            accounts.append(stored)
        }
        ensureSingleActive(&accounts)
        stored = accounts.first { $0.id == account.id } ?? stored
        try saveAccounts(accounts)

        let target = OsmAccountStore.credentialTarget(for: account.id)
        let label = account.authenticationMethod == .basicPassword ? account.userName : account.displayName
        let normalizedSecret: String? = {
            guard let secret = secret else { return nil }
            if secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            return account.authenticationMethod == .oauth2 ? secret.trimmingCharacters(in: .whitespacesAndNewlines) : secret
        }()
        if let normalizedSecret = normalizedSecret {
            credentialStore.set(target: target, value: normalizedSecret, label: label)
        } else if let existing = existing, existing.authenticationMethod != account.authenticationMethod || existing.userName != account.userName {
            credentialStore.delete(target: target)
        }
    }

    public func setActive(_ id: String) throws {
        var accounts = try load()
        guard let index = accounts.firstIndex(where: { $0.id == id }) else {
            throw OsmApiError.invalidData("OSM 账号不存在。")
        }
        for i in accounts.indices { accounts[i].isActive = (i == index) }
        try saveAccounts(accounts)
    }

    public func delete(_ id: String) throws {
        var accounts = try load()
        accounts.removeAll { $0.id == id }
        ensureSingleActive(&accounts)
        if accounts.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
        } else {
            try saveAccounts(accounts)
        }
        credentialStore.delete(target: OsmAccountStore.credentialTarget(for: id))
    }

    // MARK: Queries

    public func getActive() -> OsmAccount? {
        (try? load())?.first { $0.isActive }
    }

    public func getCredential(_ account: OsmAccount) -> OsmAccountCredential? {
        let value = credentialStore.get(target: OsmAccountStore.credentialTarget(for: account.id))
        guard let secret = value, !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let userName = account.authenticationMethod == .basicPassword
            ? account.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            : account.displayName
        return OsmAccountCredential(method: account.authenticationMethod, userName: userName, secret: secret)
    }

    public func getAccessToken(_ account: OsmAccount) -> String? {
        guard account.authenticationMethod == .oauth2 else { return nil }
        return getCredential(account)?.secret
    }

    public func hasCredential(_ account: OsmAccount) -> Bool {
        getCredential(account) != nil
    }
}
