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

/// 从邮件正文提取验证码。
/// 规则对齐参考工具「注册表格生成工具」：
/// 1. 去掉邮件页脚（版权/退订/This email was sent by...）避免误取页脚数字
/// 2. 支持 "1 2 3 4 5 6" 这种带空格分隔的验证码
/// 3. 中英关键词就近 0~20 字符内取 4~8 位数字
/// 4. 关键词存在时取距离最近的独立数字
/// 5. 兜底：独立 6 位数字优先，再 4~8 位，排除年份/全相同
/// 6. 字母数字混合码 6~10 位
enum CodeExtractor {

    private static let footerMarkers = [
        "This email was sent by", "此邮件由", "本邮件由",
        "Unsubscribe", "unsubscribe", "© ", "Copyright",
        "版权所有", "All rights reserved"
    ]

    private static let keywordPattern = #"(?i)(verification\s*code|verify\s*code|security\s*code|confirmation\s*code|login\s*code|one[\s\-]*time\s*(?:code|password|passcode)|your\s*code|code\s*(?:is|:|：)|passcode|\botp\b|\bpin\b|g-?code|验证码|校验码|动态码|确认码|安全码|驗證碼)"#

    private static let nearDigitPatterns = [
        #"(?i)(?:verification\s*code|verify\s*code|security\s*code|confirmation\s*code|login\s*code|one[\s\-]*time\s*(?:code|password|passcode)|your\s*code|code\s*(?:is|:|：)|passcode|\botp\b)[^0-9A-Za-z]{0,20}([0-9]{4,8})(?![0-9A-Za-z])"#,
        #"(?:验证码|校验码|动态码|确认码|安全码|驗證碼)[^0-9A-Za-z]{0,20}([0-9]{4,8})(?![0-9A-Za-z])"#
    ]

    /// 从最近一封含验证码的邮件里提取，返回所有候选（按邮件时间倒序）
    static func extract(from mails: [FetchedMail]) -> [CodeResult] {
        let sorted = mails.enumerated().sorted { a, b in
            let da = parseDate(a.element.dateString)
            let db = parseDate(b.element.dateString)
            if let da = da, let db = db, da != db { return da > db }
            return a.offset < b.offset
        }.map { $0.element }

        var results: [CodeResult] = []
        for mail in sorted {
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

    private static func extractOne(from body: String) -> (value: String, context: String)? {
        var text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        text = stripFooter(text)
        text = despaceDigits(text)

        // 1) 关键词 + 就近数字（最可靠）
        for pattern in nearDigitPatterns {
            if let hit = firstCapture(pattern, in: text), isValidCode(hit.value) {
                return (hit.value, "关键词就近: \(hit.context)")
            }
        }

        // 2) 有关键词时，取离关键词最近的独立数字
        if let keywordRange = firstRange(keywordPattern, in: text) {
            if let best = nearestDigit(to: keywordRange, in: text) {
                return (best.value, "关键词邻近: \(best.context)")
            }
        }

        // 3) 兜底：独立 6 位优先，再 4/5/7/8 位
        if let code = firstStandaloneDigit(in: text, lengths: [6, 4, 5, 7, 8]) {
            return (code, "正文独立数字")
        }

        // 4) 字母数字混合码
        if let code = firstAlnumCode(in: text) {
            return (code, "正文混合码")
        }
        return nil
    }

    // MARK: - 工具方法

    /// 把 "1 2 3 4 5 6" / "1-2-3-4-5-6" 压成 "123456"
    private static func despaceDigits(_ text: String) -> String {
        let pattern = #"(?<![0-9A-Za-z])([0-9])(?:[ \t\-]([0-9])){3,7}(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let raw = ns.substring(with: match.range)
            let digits = raw.filter { $0.isNumber }
            if digits.count >= 4 && digits.count <= 8 {
                result = result.replacingCharacters(in: match.range, with: digits) as NSString
            }
        }
        return result as String
    }

    private static func stripFooter(_ text: String) -> String {
        var cut = text.endIndex
        for marker in footerMarkers {
            if let r = text.range(of: marker, options: .caseInsensitive), r.lowerBound < cut {
                cut = r.lowerBound
            }
        }
        return cut == text.endIndex ? text : String(text[..<cut])
    }

    private static func firstCapture(_ pattern: String, in text: String) -> (value: String, context: String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        let value = String(text[r])
        let lo = max(0, match.range.location - 10)
        let hi = min((text as NSString).length, match.range.location + match.range.length + 20)
        let context = (text as NSString).substring(with: NSRange(location: lo, length: max(0, hi - lo)))
            .replacingOccurrences(of: "\n", with: " ")
        return (value, context)
    }

    private static func firstRange(_ pattern: String, in text: String) -> NSRange? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range
    }

    /// 在关键词附近 30 字符内找距离最近的独立 4~8 位数字
    private static func nearestDigit(to keyword: NSRange, in text: String) -> (value: String, context: String)? {
        let digitPattern = #"(?<![0-9A-Za-z])([0-9]{4,8})(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: digitPattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var best: (NSRange, String, Int)? = nil
        for m in matches {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let value = String(text[r])
            guard isValidCode(value) else { continue }
            let center = m.range(at: 1).location
            let distance = min(abs(center - keyword.location),
                               abs(center - (keyword.location + keyword.length)))
            if distance <= 30 && (best == nil || distance < best!.2) {
                best = (m.range(at: 1), value, distance)
            }
        }
        guard let b = best else { return nil }
        return (b.1, "距关键词 \(b.2) 字符")
    }

    private static func firstStandaloneDigit(in text: String, lengths: [Int]) -> String? {
        for n in lengths {
            let pattern = "(?<![0-9A-Za-z])([0-9]{\(n)})(?![0-9A-Za-z])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for m in matches {
                guard let r = Range(m.range(at: 1), in: text) else { continue }
                let value = String(text[r])
                if isValidCode(value) { return value }
            }
        }
        return nil
    }

    private static func firstAlnumCode(in text: String) -> String? {
        let pattern = #"(?<![0-9A-Za-z])([A-Za-z0-9]{6,10})(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for m in matches {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let value = String(text[r])
            if value.rangeOfCharacter(from: .letters) != nil,
               value.rangeOfCharacter(from: .decimalDigits) != nil {
                return value
            }
        }
        return nil
    }

    private static func isValidCode(_ candidate: String) -> Bool {
        if candidate.count == 4, let year = Int(candidate), year >= 1900 && year <= 2099 {
            return false
        }
        if Set(candidate).count == 1 { return false }
        return true
    }

    private static func parseDate(_ string: String) -> Date? {
        if string.isEmpty { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: string) { return d }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z"] {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: string) { return d }
        }
        return nil
    }
}
