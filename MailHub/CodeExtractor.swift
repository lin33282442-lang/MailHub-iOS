import Foundation

/// 验证码提取结果
struct CodeResult: Identifiable, Hashable {
    let id = UUID()
    let code: String
    let subject: String
    let date: String
    let source: String   // 命中上下文片段

    var idValue: String { code }
}

/// 从邮件正文提取验证码
///
/// 策略（按优先级）：
/// 1. 关键词邻近匹配："验证码/校验码/动态码/ verification code / one-time code" 附近的数字串
/// 2. 纯数字兜底：4-8 位独立数字（排除纯年份、过长号码）
/// 3. 字母数字混合码：20 分钟内邮件里的 6-10 位混合串
enum CodeExtractor {

    /// 从最近一封含验证码的邮件里提取，返回所有候选（按邮件时间倒序）
    static func extract(from mails: [FetchedMail]) -> [CodeResult] {
        var results: [CodeResult] = []
        for mail in mails {
            if let code = extractOne(from: mail.body) {
                results.append(CodeResult(
                    code: code.value,
                    subject: mail.subject,
                    date: mail.dateString,
                    source: code.context
                ))
            }
        }
        return results
    }

    /// 从单封正文提取最可能的一个验证码
    private static func extractOne(from body: String) -> (value: String, context: String)? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 1) 关键词邻近匹配
        let keywords = ["验证码", "校验码", "动态码", "安全码", "确认码",
                        "verification code", "verify code", "one-time code", "otp", "code"]
        let lower = text.lowercased()

        for keyword in keywords {
            var searchStart = lower.startIndex
            while let range = lower.range(of: keyword.lowercased(), range: searchStart..<lower.endIndex) {
                // 取关键词后 60 字符作为上下文
                let afterStart = range.upperBound
                let afterEnd = text.index(afterStart, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
                let context = String(text[afterStart..<afterEnd])
                if let code = firstCode(in: context) {
                    return (code, "\(keyword)：\(context.trimmingCharacters(in: .whitespacesAndNewlines))")
                }
                // 关键词前 30 字符也看一眼（如 "123456 是您的验证码"）
                let beforeStart = text.index(range.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
                let before = String(text[beforeStart..<range.lowerBound])
                if let code = firstCode(in: before) {
                    return (code, "\(code) \(keyword)")
                }
                searchStart = range.upperBound
            }
        }

        // 2) 兜底：全文找第一个独立的 4-8 位数字
        if let code = firstCode(in: text) {
            return (code, "正文数字")
        }
        return nil
    }

    /// 在文本里找第一个像验证码的串
    private static func firstCode(in text: String) -> String? {
        let pattern = #"(?<![0-9A-Za-z])([0-9]{4,8}|[A-Za-z0-9]{6,10})(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let r = Range(match.range(at: 1), in: text) else { return nil }
        let candidate = String(text[r])
        // 排除纯年份（19xx/20xx）和全相同数字
        if candidate.count == 4, let year = Int(candidate),
           year >= 1900 && year <= 2099 { return nil }
        if Set(candidate).count == 1 { return nil }
        return candidate
    }
}
