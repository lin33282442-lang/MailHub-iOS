import Foundation

/// 用 client_id + refresh_token 向微软 OAuth 端点换取短期 access_token。
/// refresh_token 是"长期钥匙"，access_token 才是 IMAP XOAUTH2 真正需要的"门票"。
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
            return "连接微软令牌端点失败（\(host(of: endpoint))）：\(e.localizedDescription)"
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
    /// 内存缓存：refreshToken 前缀 -> (accessToken, 过期时间)。避免每次解析都换 token。
    private static var cache: [String: (token: String, expiry: Date)] = [:]
    private static let lock = NSLock()

    /// 换取 access_token：先试新端点（带 IMAP scope），失败再试 Live SDK 旧端点。
    static func accessToken(clientId: String, refreshToken: String) async throws -> String {
        let cacheKey = String(refreshToken.prefix(80))

        lock.lock()
        if let cached = cache[cacheKey], cached.expiry > Date().addingTimeInterval(60) {
            lock.unlock()
            return cached.token
        }
        lock.unlock()

        var lastError: Error = TokenRefreshError.noAccessToken("未尝试任何端点")

        // 端点 1：Microsoft identity v2.0（consumers）—— 明确声明 IMAP 委托权限
        let v2 = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token"
        do {
            let token = try await request(
                endpoint: v2,
                clientId: clientId,
                refreshToken: refreshToken,
                scope: "https://outlook.office.com/IMAP.AccessAsUser.All offline_access"
            )
            saveCache(token, key: cacheKey)
            return token
        } catch {
            lastError = error
        }

        // 端点 2：Live SDK 旧端点（不带 scope，沿用签发时的权限）
        let live = "https://login.live.com/oauth20_token.srf"
        do {
            let token = try await request(
                endpoint: live,
                clientId: clientId,
                refreshToken: refreshToken,
                scope: nil
            )
            saveCache(token, key: cacheKey)
            return token
        } catch {
            lastError = error
        }

        throw lastError
    }

    private static func saveCache(_ token: String, key: String) {
        // access_token 通常 1 小时有效，这里保守按 50 分钟缓存
        lock.lock()
        cache[key] = (token, Date().addingTimeInterval(50 * 60))
        lock.unlock()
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
                                refreshToken: String, scope: String?) async throws -> String {
        guard let url = URL(string: endpoint) else { throw TokenRefreshError.invalidEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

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

        return token
    }
}
