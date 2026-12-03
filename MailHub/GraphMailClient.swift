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
            return "邮件接口 HTTP \(code): \(String(body.prefix(160)))"
        case .badResponse: return "邮件接口响应无法解析"
        case .empty: return "HTTPS 通道未取到邮件"
        }
    }
}

/// 走 HTTPS 443 用 access_token 拉邮件正文。
/// 用途：部分网络（尤其手机/公共 WiFi）会封 993 端口导致 IMAP 直接 NWError 0 / 连接已断开，
/// 但 443 通常可用。此时用 Graph / Outlook REST 取最近邮件，照样能提取验证码。
/// 同时扫描「收件箱」和「垃圾箱」（验证码邮件常被丢进垃圾箱，参考工具也这么做）。
enum GraphMailClient {

    static func fetchMails(accessToken: String, limit: Int = 15) async throws -> [FetchedMail] {
        let urls = buildEndpoints(limit: limit)
        var collected: [FetchedMail] = []
        var failures: [String] = []

        for urlString in urls {
            do {
                let mails = try await request(urlString: urlString, token: accessToken)
                collected.append(contentsOf: mails)
            } catch {
                let host = URL(string: urlString)?.host ?? "接口"
                let api = urlString.contains("graph.microsoft.com") ? "Graph" : "Outlook REST"
                failures.append("\(api)(\(host)): \(error.localizedDescription)")
            }
        }

        if collected.isEmpty {
            if failures.isEmpty { throw GraphMailError.empty }
            throw GraphMailError.http(0, "全部接口失败 -> " + failures.joined(separator: " | "))
        }

        // 去重（同一封邮件可能同时被 Graph 与 Outlook REST 返回）
        var seen = Set<String>()
        return collected.filter { mail in
            let key = mail.subject + "|" + mail.dateString + "|" + String(mail.body.prefix(60))
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    private static func buildEndpoints(limit: Int) -> [String] {
        var urls: [String] = []
        for folder in ["inbox", "junkemail"] {
            // Microsoft Graph v1.0
            if let u = makeURL("https://graph.microsoft.com/v1.0/me/mailFolders/\(folder)/messages",
                               items: [("$top", "\(limit)"),
                                       ("$select", "subject,body,receivedDateTime"),
                                       ("$orderby", "receivedDateTime desc")]) {
                urls.append(u)
            }
            // Outlook REST v2.0（兼容 .default audience 的旧 token）
            let legacyFolder = folder == "inbox" ? "Inbox" : "JunkEmail"
            if let u = makeURL("https://outlook.office.com/api/v2.0/me/\(legacyFolder)/messages",
                               items: [("$top", "\(limit)"),
                                       ("$select", "Subject,Body,DateTimeReceived"),
                                       ("$orderby", "DateTimeReceived desc")]) {
                urls.append(u)
            }
        }
        return urls
    }

    private static func makeURL(_ base: String, items: [(String, String)]) -> String? {
        guard var components = URLComponents(string: base) else { return nil }
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.string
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

    private static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html
        if let regex = try? NSRegularExpression(pattern: "(?is)<(script|style).*?>.*?</\\1>") {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&#39;", with: "'", options: .caseInsensitive)
        return text
    }
}
