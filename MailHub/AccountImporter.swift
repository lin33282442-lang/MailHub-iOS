import Foundation

/// TXT 导入结果统计
struct ImportResult: Identifiable {
    let id = UUID()
    var accounts: [MailAccount] = []
    var totalLines: Int = 0
    var skipped: Int = 0
    var duplicates: Int = 0
    var withToken: Int = 0
}

/// 从 TXT 文本自动识别邮箱账号
///
/// 主格式（4 段，---- 分隔）：
///   email----password----uuid----oauthToken
/// 例：
///   example01@hotmail.com----lqnxuvz4125----9e5f94bc-....----M.C508_BAY.0.U.MsaArtifacts...
///
/// 兼容格式（每行一条）：
///   email:password / email,password / email;password / email|password / email password
///   email----password----imap.xxx.com   （第三段为自定义主机）
///
/// 自动跳过空行、注释行、表头；自动推断 IMAP 主机；按邮箱去重。
enum AccountImporter {

    static func parse(_ text: String) -> ImportResult {
        var result = ImportResult()
        var seen = Set<String>()

        let pattern = "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}"
        let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            result.totalLines += 1

            if line.hasPrefix("#") || line.hasPrefix("//") {
                result.skipped += 1
                continue
            }
            if line.lowercased().contains("password") && !line.lowercased().contains("@") {
                result.skipped += 1
                continue
            }

            guard let regex = regex,
                  let match = regex.firstMatch(in: line, options: [],
                                               range: NSRange(line.startIndex..., in: line)),
                  let emailRange = Range(match.range, in: line) else {
                result.skipped += 1
                continue
            }

            let email = String(line[emailRange]).lowercased()
            let tail = String(line[emailRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            var password: String
            var token = ""
            var clientId = ""
            var customHost: String? = nil

            if tail.contains("----") {
                // 主格式：按 ---- 拆成多段
                // 多字符分隔符的 split 是 iOS 16 才有的，老系统上用 components
                let parts = tail.components(separatedBy: "----")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

                password = parts.first ?? ""
                // 第三段：UUID（client_id）或自定义 IMAP 主机
                if parts.count >= 2 {
                    let third = parts[1]
                    if isHostLike(third) {
                        customHost = third
                    } else if isUUID(third) {
                        clientId = third
                    }
                }
                // 第四段及以后：最长的那段视为 refresh_token（通常远超 40 字符）
                let candidates = parts.dropFirst(2)
                if let longest = candidates.max(by: { $0.count < $1.count }), longest.count >= 40 {
                    token = longest
                }
                // 若第三段不是主机也不是 UUID 而是令牌
                if token.isEmpty, parts.count >= 2 {
                    let third = parts[1]
                    if third.count >= 40 { token = third }
                }
            } else {
                // 兼容格式：单分隔符
                var clean = tail.trimmingCharacters(in: .whitespacesAndNewlines)
                let leading = CharacterSet(charactersIn: ":,;| \t\u{2013}\u{2014}\u{FF0C}\u{FF1A}\u{FF1B}")
                clean = clean.trimmingCharacters(in: leading)
                for sep in ["\u{2014}\u{2014}", "---", "||", ";;", "|", ";", "\t"] {
                    if let idx = clean.range(of: sep) {
                        clean = String(clean[..<idx.lowerBound])
                        break
                    }
                }
                password = clean.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            guard !password.isEmpty else {
                result.skipped += 1
                continue
            }
            if seen.contains(email) {
                result.duplicates += 1
                continue
            }
            seen.insert(email)

            let resolved = customHost.map { ($0, 993) } ?? inferHost(for: email)
            var account = MailAccount(
                email: email,
                password: password,
                protocolType: .imap,
                host: resolved.0,
                port: resolved.1,
                remark: token.isEmpty ? "TXT 导入" : "TXT 导入 · OAuth2"
            )
            if !token.isEmpty {
                account.oauthToken = token
                account.clientId = clientId
                result.withToken += 1
            }
            result.accounts.append(account)
        }
        return result
    }

    /// 判断是否为 UUID 格式（OAuth2 client_id）
    private static func isUUID(_ value: String) -> Bool {
        guard value.count == 36 else { return false }
        let pattern = "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isHostLike(_ value: String) -> Bool {
        guard value.contains("."), !value.contains(" "), value.count < 80 else { return false }
        let lowered = value.lowercased()
        return lowered.hasPrefix("imap.") || lowered.hasPrefix("pop.") ||
               lowered.contains("office365") || lowered.contains("outlook") ||
               lowered.contains("gmail") || lowered.contains("qq.com") ||
               lowered.contains("163.com") || lowered.contains("yahoo")
    }

    /// 根据邮箱域名推断常见服务商的 IMAP 服务器
    private static func inferHost(for email: String) -> (String, Int) {
        let domain = email.split(separator: "@").last.map(String.init) ?? ""
        let map: [String: String] = [
            "gmail.com": "imap.gmail.com",
            "googlemail.com": "imap.gmail.com",
            "qq.com": "imap.qq.com",
            "foxmail.com": "imap.qq.com",
            "163.com": "imap.163.com",
            "126.com": "imap.126.com",
            "yeah.net": "imap.yeah.net",
            "hotmail.com": "imap-mail.outlook.com",
            "outlook.com": "imap-mail.outlook.com",
            "live.com": "imap-mail.outlook.com",
            "live.cn": "imap-mail.outlook.com",
            "outlook.cn": "imap-mail.outlook.com",
            "yahoo.com": "imap.mail.yahoo.com",
            "yahoo.cn": "imap.mail.yahoo.com",
            "sina.com": "imap.sina.com.cn",
            "sina.cn": "imap.sina.com.cn",
            "sohu.com": "imap.sohu.com",
            "139.com": "imap.139.com",
            "189.cn": "imap.189.cn",
            "aliyun.com": "imap.aliyun.com",
            "tom.com": "imap.tom.com",
            "21cn.com": "imap.21cn.com",
            "icloud.com": "imap.mail.me.com",
            "me.com": "imap.mail.me.com",
            "mac.com": "imap.mail.me.com"
        ]
        if let host = map[domain] { return (host, 993) }
        return ("imap.\(domain)", 993)
    }
}
