import Foundation

/// 一次换取令牌的结果。
/// 微软 v2.0 端点会「轮换」refresh_token，返回的 refresh_token 必须回写账号，
/// 否则下一次刷新就会失效（参考工具里 token_updated / _save_tokens 的作用）。
struct TokenResult {
    let accessToken: String
    let refreshToken: String
}

enum TokenRefreshError: LocalizedError {
    case invalidEndpoint
    case httpStatus(Int, String)
    case noAccessToken(String)
    case network(endpoint: String, Error)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "OAuth 端点无效"
        case .httpStatus(let code, let body):
            return "换取令牌失败 HTTP \(code): \(String(body.prefix(200)))"
        case .noAccessToken(let msg): return "未获取到 access_token: \(msg)"
        case .network(let endpoint, let e):
            return "连接微软令牌端点失败(\(host(of: endpoint))): \(e.localizedDescription)"
        }
    }

    private func host(of endpoint: String) -> String {
        URL(string: endpoint)?.host ?? endpoint
    }
}

private struct TokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let expires_in: Int?
    let error: String?
    let error_description: String?
}

enum TokenRefresher {
    /// 与参考工具一致：两个 v2.0 端点都试
    static let endpoints = [
        "https://login.microsoftonline.com/consumers/oauth2/v2.0/token",
        "https://login.microsoftonline.com/common/oauth2/v2.0/token"
    ]
    /// 与参考工具一致：IMAP 专用 scope + .default 兜底
    static let imapScopes = [
        "https://outlook.office.com/IMAP.AccessAsUser.All offline_access",
        "https://outlook.office.com/.default offline_access"
    ]
    /// HTTPS 443 拉邮件用的 scope（Graph / Outlook REST 两种 audience 都覆盖）
    static let webScopes = [
        "https://graph.microsoft.com/Mail.Read offline_access",
        "https://outlook.office.com/.default offline_access",
        "https://graph.microsoft.com/.default offline_access",
        "https://outlook.office.com/IMAP.AccessAsUser.All offline_access"
    ]

    private static var cache: [String: (TokenResult, Date)] = [:]
    private static let lock = NSLock()

    /// 兼容旧调用：只要 access_token
    static func accessToken(clientId: String, refreshToken: String) async throws -> String {
        try await exchange(clientId: clientId, refreshToken: refreshToken,
                           scopes: imapScopes).accessToken
    }

    /// 端点 x scope 双循环，返回第一个成功的结果（含轮换后的 refresh_token）
    static func exchange(clientId: String, refreshToken: String,
                         scopes: [String]) async throws -> TokenResult {
        let key = String(refreshToken.prefix(80)) + "|" + (scopes.first ?? "")
        lock.lock()
        if let cached = cache[key], cached.1 > Date().addingTimeInterval(60) {
            lock.unlock()
            return cached.0
        }
        lock.unlock()

        var lastError: Error = TokenRefreshError.noAccessToken("未尝试任何组合")
        for endpoint in endpoints {
            for scope in scopes {
                do {
                    let result = try await request(endpoint: endpoint, clientId: clientId,
                                                  refreshToken: refreshToken, scope: scope)
                    lock.lock()
                    cache[key] = (result, Date().addingTimeInterval(50 * 60))
                    lock.unlock()
                    return result
                } catch {
                    lastError = error
                    // 网络层不通（DNS/TLS/超时）时，同一端点的其他 scope 必然也不通，直接换端点
                    if let refreshError = error as? TokenRefreshError,
                       case .network = refreshError { break }
                }
            }
        }

        // 最后再试旧 Live SDK 端点（不带 scope，沿用签发时的权限）
        do {
            return try await request(endpoint: "https://login.live.com/oauth20_token.srf",
                                     clientId: clientId, refreshToken: refreshToken, scope: nil)
        } catch {
            throw lastError
        }
    }

    private static func formEncode(_ value: String) -> String {
        let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
        var result = ""
        for byte in value.utf8 {
            let ch = Character(UnicodeScalar(byte))
            if allowed.contains(ch) {
                result.append(ch)
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    private static func request(endpoint: String, clientId: String,
                                refreshToken: String, scope: String?) async throws -> TokenResult {
        guard let url = URL(string: endpoint) else { throw TokenRefreshError.invalidEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        var fields = [
            "client_id=\(formEncode(clientId))",
            "grant_type=refresh_token",
            "refresh_token=\(formEncode(refreshToken))"
        ]
        if let scope = scope {
            fields.append("scope=\(formEncode(scope))")
        }
        request.httpBody = fields.joined(separator: "&").data(using: .utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw TokenRefreshError.network(endpoint: endpoint, error)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let bodyString = String(data: data, encoding: .utf8) ?? ""
        guard let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw TokenRefreshError.noAccessToken("响应无法解析: \(String(bodyString.prefix(160)))")
        }
        if let err = decoded.error {
            throw TokenRefreshError.noAccessToken("\(err) \(decoded.error_description ?? "")")
        }
        guard status == 200, let token = decoded.access_token, !token.isEmpty else {
            throw TokenRefreshError.httpStatus(status, bodyString)
        }
        return TokenResult(accessToken: token,
                           refreshToken: decoded.refresh_token ?? refreshToken)
    }
}
