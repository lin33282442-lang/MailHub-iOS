import Foundation

/// TXT 导入结果统计
struct ImportResult: Identifiable {
    let id = UUID()
    var accounts: [MailAccount] = []
    var totalLines: Int = 0
    var skipped: Int = 0
    var duplicates: Int = 0
}

/// 从 TXT 文本自动识别邮箱账号
///
/// 支持的常见格式（每行一条）：
///   email@qq.com:password
///   email@qq.com----password
///   email@qq.com----password----imap.qq.com
///   email@qq.com,password
///   email@qq.com;password
///   email@qq.com|password
///   email@qq.com password
/// 同时自动跳过空行、# / // 注释行、CSV 表头，自动推断 IMAP 主机并按邮箱去重。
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

            // 注释与表头行
            if line.hasPrefix("#") || line.hasPrefix("//") {
                result.skipped += 1
                continue
            }
            if line.lowercased().contains("password") &&
                !line.lowercased().contains("@") {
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
            var tail = String(line[emailRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // 去掉邮箱与密码之间的分隔符
            let leading = CharacterSet(charactersIn: ":,;| \t\u{2013}\u{2014}\u{FF0C}\u{FF1A}\u{FF1B}")
            tail = tail.trimmingCharacters(in: leading)
            while tail.hasPrefix("-") || tail.hasPrefix("\u{2014}") {
                tail.removeFirst()
            }
            tail = tail.trimmingCharacters(in: .whitespaces)

            // 按长分隔符切出密码第一段
            var password = tail
            for sep in ["----", "\u{2014}\u{2014}", "---", "||", ";;", "|", ";", "\t"] {
                if let idx = tail.range(of: sep) {
                    password = String(tail[..<idx.lowerBound])
                    break
                }
            }
            password = password.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !password.isEmpty else {
                result.skipped += 1
                continue
            }

            if seen.contains(email) {
                result.duplicates += 1
                continue
            }
            seen.insert(email)

            // 第三段若形如域名，则作为自定义 IMAP 主机
            var hostOverride: String? = nil
            if let idx = tail.range(of: "----") {
                let candidate = String(tail[idx.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                if candidate.contains(".") && !candidate.contains(" ") {
                    hostOverride = candidate
                }
            }

            let resolved = hostOverride.map { ($0, 993) } ?? inferHost(for: email)
            let account = MailAccount(
                email: email,
                password: password,
                protocolType: .imap,
                host: resolved.0,
                port: resolved.1,
                remark: "TXT 导入"
            )
            result.accounts.append(account)
        }
        return result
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
            "outlook.com": "outlook.office365.com",
            "hotmail.com": "outlook.office365.com",
            "live.com": "outlook.office365.com",
            "live.cn": "outlook.office365.com",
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
            "mac.com": "imap.mail.me.com",
            "outlook.cn": "outlook.office365.com"
        ]
        if let host = map[domain] {
            // ProtonMail 需本地桥接，其余统一 993
            return (host, 993)
        }
        return ("imap.\(domain)", 993)
    }
}
