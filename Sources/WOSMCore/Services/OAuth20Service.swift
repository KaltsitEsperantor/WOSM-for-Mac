import Foundation
import Security
import WOSMNative

/// Errors raised while signing in through the OSM OAuth 2.0 authorization flow.
public enum OsmAuthError: LocalizedError {
    case missingClientId
    case portInUse(Int)
    case tokenExchangeFailed(String)
    case noCallbackReceived
    case authorizationDenied
    case openBrowserFailed(String)
    case invalidRedirectUri
    case missingAuthorizationCode
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingClientId: return L10n.t("Osm.Auth.MissingClientId")
        case .portInUse(let port): return OSMMessageFormat.format(L10n.t("Osm.Auth.PortInUse"), [String(port)])
        case .tokenExchangeFailed(let detail): return OSMMessageFormat.format(L10n.t("Osm.Auth.TokenExchangeFailed"), [detail])
        case .noCallbackReceived: return L10n.t("Osm.Auth.NoCallbackReceived")
        case .authorizationDenied: return L10n.t("Osm.Auth.AuthorizationDenied")
        case .openBrowserFailed(let detail): return OSMMessageFormat.format(L10n.t("Osm.Auth.OpenBrowserFailed"), [detail])
        case .invalidRedirectUri: return L10n.t("Osm.Auth.InvalidRedirectUri")
        case .missingAuthorizationCode: return L10n.t("Osm.Auth.MissingAuthorizationCode")
        case .cancelled: return "Authorization cancelled."
        }
    }
}

/// OSM OAuth 2.0 authorization code flow with PKCE (S256) and a loopback redirect listener.
public final class OAuth20Service {
    public static let authorizeEndpoint = "https://www.openstreetmap.org/oauth2/authorize"
    public static let tokenEndpoint = "https://www.openstreetmap.org/oauth2/token"
    public static let defaultClientId = "8aNtmJVOyAGmqmcNugbM3m35K33-nlfv2_fm0Q-bYJM"
    public static let callbackPath = "/oauth_authorization"
    public static let defaultPort = 8111
    public static let defaultRedirectUri = "http://127.0.0.1:8111/oauth_authorization"
    public static let defaultScopes = ["read_prefs", "write_prefs", "write_api", "read_gpx", "write_gpx", "write_notes"]
    public static let callbackTimeout: TimeInterval = 120

    public struct AuthorizationRequest {
        public var clientId: String
        public var clientSecret: String
        public var redirectUri: String
        public var port: Int
        public var scopes: [String]

        public init(clientId: String, clientSecret: String = "", redirectUri: String = "", port: Int = OAuth20Service.defaultPort, scopes: [String] = OAuth20Service.defaultScopes) {
            self.clientId = clientId
            self.clientSecret = clientSecret
            self.redirectUri = redirectUri
            self.port = port
            self.scopes = scopes
        }
    }

    public struct AuthorizationResult {
        public var displayName: String
        public var accessToken: String
        public var expiresAt: Date?
    }

    private let lock = NSLock()
    private var server: WOSMLoopbackServer?
    private var expectedState = ""
    private var effectiveRedirectUri = ""
    private var completion: ((Result<AuthorizationResult, Error>) -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?
    private var tokenTask: URLSessionDataTask?
    private var account: OsmAccount?
    private var request: AuthorizationRequest?
    private var finished = false

    public init() {}

    /// Runs the interactive sign-in. `completion` is invoked once on the main queue.
    public func signIn(account: OsmAccount, request: AuthorizationRequest, completion: @escaping (Result<AuthorizationResult, Error>) -> Void) {
        let clientId = request.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty else {
            DispatchQueue.main.async { completion(.failure(OsmAuthError.missingClientId)) }
            return
        }
        self.account = account
        self.request = request
        self.completion = completion
        finished = false

        // Resolve the redirect URI and bind the loopback listener.
        var boundServer: WOSMLoopbackServer?
        let redirectText = request.redirectUri.trimmingCharacters(in: .whitespacesAndNewlines)
        if !redirectText.isEmpty {
            guard let url = URL(string: redirectText), let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"), let host = url.host, OsmAccountStore.isLoopbackHost(host) else {
                finish(.failure(OsmAuthError.invalidRedirectUri))
                return
            }
            let port = url.port ?? (scheme == "https" ? 443 : 80)
            guard let portValue = UInt16(exactly: port) else {
                finish(.failure(OsmAuthError.portInUse(port)))
                return
            }
            boundServer = try? WOSMLoopbackServer(port: portValue)
            guard let started = boundServer else {
                finish(.failure(OsmAuthError.portInUse(port)))
                return
            }
            var components = URLComponents()
            components.scheme = scheme
            components.host = host
            components.port = url.port
            components.path = url.path
            effectiveRedirectUri = components.string ?? redirectText
            server = started
        } else {
            let startPort = (1...65535).contains(request.port) ? request.port : OAuth20Service.defaultPort
            var chosen: WOSMLoopbackServer?
            var chosenPort = startPort
            for offset in 0..<10 {
                let candidate = startPort + offset
                guard candidate <= 65535, let portValue = UInt16(exactly: candidate) else { break }
                if let started = try? WOSMLoopbackServer(port: portValue) {
                    chosen = started
                    chosenPort = candidate
                    break
                }
            }
            guard let started = chosen else {
                finish(.failure(OsmAuthError.portInUse(startPort)))
                return
            }
            server = started
            effectiveRedirectUri = "http://127.0.0.1:\(chosenPort)\(OAuth20Service.callbackPath)"
        }

        let state = OAuth20Service.randomBase64URL(byteCount: 32)
        let verifier = OAuth20Service.randomBase64URL(byteCount: 32)
        let challenge = OAuth20Service.base64URL(WOSMSHA256Data(Data(verifier.utf8)))
        expectedState = state
        codeVerifierStored = verifier

        var components = URLComponents(string: OAuth20Service.authorizeEndpoint)
        components?.percentEncodedQueryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: effectiveRedirectUri),
            URLQueryItem(name: "scope", value: request.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
        ]
        guard let authorizeURL = components?.url else {
            finish(.failure(OsmAuthError.openBrowserFailed("invalid authorization URL")))
            return
        }

        server?.handler = { [weak self] target in
            return self?.handle(target: target) ?? OAuth20Service.httpResponse(status: 404, title: "Not Found", message: "This is not an OpenStreetMap authorization callback.")
        }
        server?.start()

        if !WOSMOpenURLInBrowser(authorizeURL) {
            finish(.failure(OsmAuthError.openBrowserFailed(authorizeURL.absoluteString)))
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.finish(.failure(OsmAuthError.noCallbackReceived))
        }
        timeoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + OAuth20Service.callbackTimeout, execute: work)
    }

    /// Cancels an in-progress authorization.
    public func cancel() {
        finish(.failure(OsmAuthError.cancelled))
    }

    // MARK: - Callback handling

    private func handle(target: String) -> String {
        let query = OAuth20Service.parseQuery(target)
        guard let state = query["state"], state == expectedState else {
            return OAuth20Service.httpResponse(status: 404, title: "Not Found", message: "This is not an OpenStreetMap authorization callback.")
        }
        if let error = query["error"], !error.isEmpty {
            let message = L10n.t("Osm.Auth.AuthorizationDenied")
            finish(.failure(OsmAuthError.authorizationDenied))
            return OAuth20Service.httpResponse(status: 400, title: "Authorization denied", message: message)
        }
        guard let code = query["code"], !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let message = L10n.t("Osm.Auth.MissingAuthorizationCode")
            finish(.failure(OsmAuthError.missingAuthorizationCode))
            return OAuth20Service.httpResponse(status: 400, title: "Bad Request", message: message)
        }
        let response = OAuth20Service.httpResponse(status: 200, title: "Success", message: "Authorization complete. You can close this tab and return to the application.")
        DispatchQueue.main.async { [weak self] in
            self?.exchange(code: code)
        }
        return response
    }

    private func exchange(code: String) {
        guard let request = request, let account = account else { return }
        var pairs: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("client_id", request.clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("redirect_uri", effectiveRedirectUri),
            ("code", code),
            ("code_verifier", codeVerifierStored ?? ""),
        ]
        let secret = request.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty { pairs.append(("client_secret", secret)) }
        let body = pairs.map { "\(OAuth20Service.percentEncode($0.0))=\(OAuth20Service.percentEncode($0.1))" }.joined(separator: "&")
        guard let url = URL(string: OAuth20Service.tokenEndpoint) else {
            finish(.failure(OsmAuthError.tokenExchangeFailed("invalid token endpoint")))
            return
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = Data(body.utf8)
        urlRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("WOSM-macOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        urlRequest.timeoutInterval = 100
        let task = URLSession.shared.dataTask(with: urlRequest) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.finish(.failure(OsmAuthError.tokenExchangeFailed(error.localizedDescription)))
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0, options: []) as? [String: Any] } ?? nil
                if !(200..<300).contains(status) {
                    let detail: String
                    if let description = json?["error_description"] as? String, !description.isEmpty {
                        detail = description
                    } else if let code = json?["error"] as? String, !code.isEmpty {
                        detail = code
                    } else {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        detail = trimmed.isEmpty ? "HTTP \(status)" : String(trimmed.prefix(200)) + (trimmed.count > 200 ? "…" : "")
                    }
                    self.finish(.failure(OsmAuthError.tokenExchangeFailed(detail)))
                    return
                }
                guard let token = json?["access_token"] as? String, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.finish(.failure(OsmAuthError.tokenExchangeFailed("missing access_token")))
                    return
                }
                let credential = OsmAccountCredential(method: .oauth2, userName: account.displayName, secret: token)
                OsmApiClient.getUserDisplayName(apiBaseUrl: account.apiBaseUrl, credential: credential) { result in
                    switch result {
                    case .success(let displayName):
                        self.finish(.success(AuthorizationResult(displayName: displayName, accessToken: token, expiresAt: nil)))
                    case .failure(let error):
                        self.finish(.failure(error))
                    }
                }
            }
        }
        tokenTask = task
        task.resume()
    }

    private var codeVerifierStored: String?

    // MARK: - Helpers

    private func finish(_ result: Result<AuthorizationResult, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let callback = completion
        completion = nil
        lock.unlock()
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        tokenTask?.cancel()
        tokenTask = nil
        let runningServer = server
        server = nil
        runningServer?.stop()
        DispatchQueue.main.async {
            callback?(result)
        }
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func percentEncode(_ value: String) -> String {
        TileUrlTemplateExpander.percentEncodeRFC3986(value)
    }

    private static func parseQuery(_ target: String) -> [String: String] {
        guard let questionIndex = target.firstIndex(of: "?") else { return [:] }
        let query = String(target[target.index(after: questionIndex)...])
        var result: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts.first ?? "").removingPercentEncoding ?? String(parts.first ?? "")
            let value = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    private static func httpResponse(status: Int, title: String, message: String) -> String {
        let statusText: String
        switch status {
        case 200: statusText = "200 OK"
        case 400: statusText = "400 Bad Request"
        default: statusText = "\(status)"
        }
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>\(escape(title))</title></head><body><h1>\(escape(title))</h1><p>\(escape(message))</p></body></html>"
        let bodyData = Data(html.utf8)
        return "HTTP/1.1 \(statusText)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n\(html)"
    }
}
