import Foundation

enum GraphMailError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case badResponse
    case empty

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "邮件接口地址无效"
        case .http(let code, let body):
            // 把 error.message 抽出来，别让 prefix 截断关键原因
            // （例如 "Protocol 'Bearer' failed to validate because The token could not be read."）
            var message = String(body.prefix(300))
            if let data = body.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = json["error"] as? [String: Any],
               let text = error["message"] as? String {
                message = text
            }
            return "邮件接口 HTTP \(code): \(message)"
        case .badResponse: return "邮件接口响应无法解析"
        case .empty: return "HTTPS 通道未取到邮件"
        }
    }
}

/// token 的 audience 决定它该打哪个接口，二者必须配对：
/// - graph.microsoft.com/.default 换出的 token -> Microsoft Graph
/// - outlook.office.com / 无 scope 换出的 token -> Outlook REST v2.0
/// 拿错 audience 会稳定返回 401 InvalidAuthenticationToken。
enum WebChannel {
    case graph
    case outlookRest

    var label: String {
        switch self {
        case .graph: return "Microsoft Graph"
        case .outlookRest: return "Outlook REST v2.0"
        }
    }
}

/// 走 HTTPS 443 用 access_token 拉邮件正文。
/// 用途：部分网络（尤其手机/公共 WiFi）会封 993 端口导致 IMAP 直接 NWError 0 / 连接已断开，
/// 但 443 通常可用。此时用 Graph / Outlook REST 取最近邮件，照样能提取验证码。
/// 同时扫描「收件箱」和「垃圾箱」（验证码邮件常被丢进垃圾箱）。
enum GraphMailClient {

    static func channel(for scope: String) -> WebChannel {
        scope.contains("graph.microsoft.com") ? .graph : .outlookRest
    }

    static func fetchMails(accessToken: String, scope: String,
                           limit: Int = 15) async throws -> [FetchedMail] {
        let channel = channel(for: scope)
        let urls = buildEndpoints(channel: channel, limit: limit)
        var collected: [FetchedMail] = []
        var failures: [String] = []

        for urlString in urls {
            do {
                let mails = try await request(urlString: urlString, token: accessToken)
                collected.append(contentsOf: mails)
            } catch {
                let host = URL(string: urlString)?.host ?? "接口"
                failures.append("\(channel.label)(\(host)): \(error.localizedDescription)")
            }
        }

        if collected.isEmpty {
            if failures.isEmpty { throw GraphMailError.empty }
            throw GraphMailError.http(0, "全部接口失败 -> " + failures.joined(separator: " | "))
        }

        // 去重（同一封邮件可能同时被 /me/messages 与 folder 接口返回）
        var seen = Set<String>()
        return collected.filter { mail in
            let key = mail.subject + "|" + mail.dateString + "|" + String(mail.body.prefix(60))
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    /// URL 直接拼接（不用 URLComponents）：实测 query 里的 `$` 必须保留原样，
    /// 且 $orderby 的空格用 %20。所有 URL 均在真实账号上验证过 HTTP 200。
    private static func buildEndpoints(channel: WebChannel, limit: Int) -> [String] {
        switch channel {
        case .graph:
            // 实测：$select=subject,body,receivedDateTime + $orderby=receivedDateTime desc -> 200 且带正文
            let folders = [
                "https://graph.microsoft.com/v1.0/me/messages",
                "https://graph.microsoft.com/v1.0/me/mailFolders/junkemail/messages",
                "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages"
            ]
            return folders.map {
                $0 + "?$top=\(limit)&$select=subject,body,receivedDateTime&$orderby=receivedDateTime%20desc"
            }
        case .outlookRest:
            // 实测：带 $orderby 或 $select 里放 Body 会返回 400，故只用 $top，
            // 服务端默认返回 Subject / Body / DateTimeReceived 全字段。
            let folders = [
                "https://outlook.office.com/api/v2.0/me/messages",
                "https://outlook.office.com/api/v2.0/me/JunkEmail/messages",
                "https://outlook.office.com/api/v2.0/me/Inbox/messages"
            ]
            return folders.map { $0 + "?$top=\(limit)" }
        }
    }

    private static func request(urlString: String, token: String) async throws -> [FetchedMail] {
        guard let url = URL(string: urlString) else { throw GraphMailError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GraphMailError.http(0, error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw GraphMailError.http(status, String(data: data, encoding: .utf8) ?? "")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["value"] as? [[String: Any]] else {
            throw GraphMailError.badResponse
        }

        var result: [FetchedMail] = []
        for (index, row) in rows.enumerated() {
            let subject = stringValue(row, "subject") ?? "(无主题)"
            let date = stringValue(row, "receivedDateTime")
                ?? stringValue(row, "DateTimeReceived") ?? ""

            var content = ""
            var bodyDict: [String: Any]? = row["body"] as? [String: Any]
            if bodyDict == nil { bodyDict = row["Body"] as? [String: Any] }
            if let body = bodyDict {
                content = (body["content"] as? String) ?? (body["Content"] as? String) ?? ""
            }

            result.append(FetchedMail(
                uid: UInt32(index + 1),
                subject: subject,
                dateString: date,
                body: stripHTML(content)
            ))
        }
        return result
    }

    /// Graph 返回小写键、Outlook REST 返回首字母大写键，这里大小写不敏感取值
    private static func stringValue(_ dict: [String: Any], _ key: String) -> String? {
        if let value = dict[key] as? String { return value }
        let lowered = key.lowercased()
        for (k, v) in dict where k.lowercased() == lowered {
            if let s = v as? String { return s }
        }
        return nil
    }

    /// Graph 返回的是完整 HTML：先去掉 script/style（否则 CSS 里的 #222222 会被当成验证码），
    /// 块级标签换成换行、其它标签换成空格，验证码才能落在独立一行上。
    private static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html
        text = text.replacingOccurrences(of: "(?is)<(script|style).*?</\\1>", with: "",
                                         options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?i)</(?:p|div|tr|td|th|li|h[1-6]|table|tbody|section|header|footer|center)>",
            with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]{0,2000}>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&lt;", with: "<", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&gt;", with: ">", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&quot;", with: "\"", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&#39;", with: "'", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&#8203;", with: "")
        text = text.replacingOccurrences(of: "\u{200C}", with: "")
        text = text.replacingOccurrences(of: "\u{200B}", with: "")
        return text
    }
}
