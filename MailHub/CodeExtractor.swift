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
/// 关键约束：注册验证码只有 **6 位或 4 位**，所以 5 位（邮编 98052、区号）、
/// 7~8 位（订单号、金额）一律不认，宁可返回「未收到」也不给错码。
///
/// 判定顺序：
/// 1. 关键词（code / verification code / 验证码…）后 0~20 字符内的 4/6 位数字
/// 2. 关键词附近 30 字符内最近的 4/6 位数字
/// 3. 独占一行的 4/6 位数字（HTML `<div>123456</div>` 也算独占一行）
/// 4. 标题含关键词时，正文里第一个独立的 6 位、再退到 4 位数字
/// 5. 都没有 → nil（界面显示「未收到」）
///
/// 另外会先裁掉签名/页脚，并排除地址类上下文（Redmond / One Microsoft Way / ZIP…），
/// 避免把微软邮箱页脚里的 98052 当成验证码。
enum CodeExtractor {

    private static let footerMarkers = [
        "This email was sent by", "此邮件由", "本邮件由",
        "Unsubscribe", "unsubscribe", "© ", "Copyright",
        "版权所有", "All rights reserved",
        "One Microsoft Way", "Redmond, WA"
    ]

    /// 地址类上下文标记：命中就说明这个数字是地址/邮编，不是验证码
    private static let addressMarkers = [
        "redmond", "one microsoft way", "wa 98", "wa 9", "united states",
        "zip", "postal", "post code", "postcode", "suite", "street", " blvd", " ave",
        "地址", "邮编", "邮政编码", "street address"
    ]

    private static let keywordPattern = #"(?i)(verification\s*code|verify\s*code|security\s*code|confirmation\s*code|login\s*code|one[\s\-]*time\s*(?:code|password|passcode)|your\s*code|code\s*(?:is|:|：)|passcode|\botp\b|\bpin\b|g-?code|verify\s+your\s+(?:email|account|identity)|confirm\s+your\s+(?:email|account)|验证码|校验码|动态码|确认码|安全码|驗證碼)"#

    /// 标题里出现这些就说明「这封就是要验证码的」，可以放心在全文里找 6 位数字
    private static let subjectHintPattern = #"(?i)(verify|verification|confirm|confirmation|security\s*code|sign[\s\-]*in|log[\s\-]*in|one[\s\-]*time|activate|验证|校验|确认|安全码|登录)"#

    /// 关键词后紧跟的 4/6 位数字（6 位优先）
    private static let nearDigitPatterns = [
        #"(?i)(?:verification\s*code|verify\s*code|security\s*code|confirmation\s*code|login\s*code|one[\s\-]*time\s*(?:code|password|passcode)|your\s*code|code\s*(?:is|:|：)|passcode|\botp\b)[^0-9A-Za-z]{0,20}(\d{6}|\d{4})(?!\d)"#,
        #"(?:验证码|校验码|动态码|确认码|安全码|驗證碼)[^0-9A-Za-z]{0,20}(\d{6}|\d{4})(?!\d)"#
    ]

    /// 独占一行的 6 位数字（允许被简单 HTML 标签包裹）
    private static let lineCode6 = #"(?m)^[ \t]*(?:<[^>\n]{0,300}>[ \t]*)*(\d{6})[ \t]*(?:<[^>\n]{0,300}>[ \t]*)*$"#
    /// 独占一行的 4 位数字
    private static let lineCode4 = #"(?m)^[ \t]*(?:<[^>\n]{0,300}>[ \t]*)*(\d{4})[ \t]*(?:<[^>\n]{0,300}>[ \t]*)*$"#

    /// 独立的 4/6 位数字
    private static let standalone6 = #"(?<![0-9A-Za-z])(\d{6})(?![0-9A-Za-z])"#
    private static let standalone4 = #"(?<![0-9A-Za-z])(\d{4})(?![0-9A-Za-z])"#

    /// 从邮件里找码。排序不是单纯按时间：
    /// 主题写「验证/确认/验证码」的邮件优先，避免被后面那封「已添加手机号」之类的通知抢走。
    static func extract(from mails: [FetchedMail]) -> [CodeResult] {
        let sorted = mails.enumerated().sorted { a, b in
            let sa = subjectScore(a.element.subject)
            let sb = subjectScore(b.element.subject)
            if sa != sb { return sa > sb }
            let da = parseDate(a.element.dateString)
            let db = parseDate(b.element.dateString)
            if let da = da, let db = db, da != db { return da > db }
            return a.offset < b.offset
        }.map { $0.element }

        var results: [CodeResult] = []
        for mail in sorted {
            if let code = extractOne(from: mail.body, subject: mail.subject) {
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

    private static func subjectScore(_ subject: String) -> Int {
        if firstRange(keywordPattern, in: subject) != nil { return 3 }
        if firstRange(subjectHintPattern, in: subject) != nil { return 2 }
        return 0
    }

    private static func extractOne(from body: String, subject: String) -> (value: String, context: String)? {
        var text = body.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")
        text = normalizeHTML(text)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        text = stripFooter(text)
        text = despaceDigits(text)

        // 1) 关键词 + 就近数字
        for pattern in nearDigitPatterns {
            if let hit = firstCapture(pattern, in: text),
               isValidCode(hit.value), !looksLikeAddress(hit.context),
               !looksLikeColor(hit.value, in: hit.context) {
                return (hit.value, "关键词就近: \(hit.context)")
            }
        }

        // 2) 关键词附近最近的独立数字
        if let keywordRange = firstRange(keywordPattern, in: text),
           let best = nearestDigit(to: keywordRange, in: text),
           !looksLikeAddress(best.context),
           !looksLikeColor(best.value, in: best.context) {
            return (best.value, "距关键词 \(best.distance) 字符: \(best.context)")
        }

        // 3) 独占一行的 6 位 / 4 位数字（验证码邮件最常见）
        for pattern in [lineCode6, lineCode4] {
            if let hit = firstCapture(pattern, in: text),
               isValidCode(hit.value), !looksLikeAddress(hit.context),
               !looksLikeColor(hit.value, in: hit.context) {
                return (hit.value, "独占一行: \(hit.context)")
            }
        }

        // 4) 关键词离得远（HTML 被压平后「一句话…隔 200 字…验证码」很常见）
        if let keywordRange = firstRange(keywordPattern, in: text),
           let best = nearestDigit(to: keywordRange, in: text, maxDistance: 300),
           !looksLikeAddress(best.context),
           !looksLikeColor(best.value, in: best.context) {
            return (best.value, "关键词 300 字内: \(best.context)")
        }

        // 5) 标题像验证/确认类邮件才做全文兜底，否则宁可不给码
        //    「Verify your email address」这种标题里没有 code，也要认
        let subjectHasKeyword = firstRange(keywordPattern, in: subject) != nil
        let subjectIsHint = subjectHasKeyword || firstRange(subjectHintPattern, in: subject) != nil
        guard subjectIsHint else { return nil }
        // 只有模糊提示（verify / confirm / 登录）时只认 6 位，4 位容易撞年份或订单尾号
        for pattern in (subjectHasKeyword ? [standalone6, standalone4] : [standalone6]) {
            if let hit = firstCapture(pattern, in: text),
               isValidCode(hit.value), !looksLikeAddress(hit.context),
               !looksLikeColor(hit.value, in: hit.context) {
                return (hit.value, "标题含关键词: \(hit.context)")
            }
        }
        return nil
    }

    // MARK: - 工具方法

    /// HTML 邮件规范化：块级标签换行，其余标签换成空格，
    /// 这样「关键词 … 数字」之间不会隔着 `<div>`、`<b>` 这类字母标签
    private static func normalizeHTML(_ text: String) -> String {
        var s = text
        s = regexReplace(#"(?i)<br\s*/?>"#, in: s, with: "\n")
        s = regexReplace(#"(?i)</(?:div|p|tr|td|th|li|h[1-6]|table|tbody|center|section|span)>"#,
                         in: s, with: "\n")
        s = regexReplace(#"<[^>\n]{1,300}>"#, in: s, with: " ")
        return s
    }

    private static func regexReplace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// 把 "1 2 3 4 5 6" / "1-2-3-4-5-6" 压成 "123456"
    private static func despaceDigits(_ text: String) -> String {
        let pattern = #"(?<![0-9A-Za-z])([0-9])(?:[ \t\-]([0-9])){3,5}(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let raw = ns.substring(with: match.range)
            let digits = raw.filter { $0.isNumber }
            if digits.count == 4 || digits.count == 6 {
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

    /// CSS 颜色值（#222222 / color:#666666）会被当成 6 位验证码，必须排除
    private static func looksLikeColor(_ value: String, in context: String) -> Bool {
        let lower = context.lowercased()
        if lower.contains("#" + value) { return true }
        if lower.range(of: "color\\s*:\\s*#?" + value, options: .regularExpression) != nil { return true }
        return false
    }

    private static func looksLikeAddress(_ context: String) -> Bool {
        let lower = context.lowercased()
        return addressMarkers.contains { lower.contains($0) }
    }

    private static func firstCapture(_ pattern: String, in text: String) -> (value: String, context: String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        let value = String(text[r])
        let ns = text as NSString
        let lo = max(0, match.range.location - 25)
        let hi = min(ns.length, match.range.location + match.range.length + 25)
        let context = ns.substring(with: NSRange(location: lo, length: max(0, hi - lo)))
            .replacingOccurrences(of: "\n", with: " ")
        return (value, context)
    }

    private static func firstRange(_ pattern: String, in text: String) -> NSRange? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range
    }

    /// 在关键词附近找距离最近的独立 4/6 位数字
    private static func nearestDigit(to keyword: NSRange, in text: String, maxDistance: Int = 30)
        -> (value: String, distance: Int, context: String)? {
        let pattern = #"(?<![0-9A-Za-z])(\d{6}|\d{4})(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var best: (String, Int, String)? = nil
        for m in matches {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let value = String(text[r])
            guard isValidCode(value) else { continue }
            let center = m.range(at: 1).location
            let distance = min(abs(center - keyword.location),
                               abs(center - (keyword.location + keyword.length)))
            guard distance <= maxDistance else { continue }
            let ctx = context(around: m.range(at: 1), in: text)
            if looksLikeAddress(ctx) { continue }
            if best == nil || distance < best!.1 { best = (value, distance, ctx) }
        }
        guard let b = best else { return nil }
        return (b.0, b.1, b.2)
    }

    private static func context(around range: NSRange, in text: String) -> String {
        let ns = text as NSString
        let lo = max(0, range.location - 25)
        let hi = min(ns.length, range.location + range.length + 25)
        return ns.substring(with: NSRange(location: lo, length: max(0, hi - lo)))
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// 只认 6 位和 4 位；排除 4 位年份、全相同数字
    private static func isValidCode(_ candidate: String) -> Bool {
        guard candidate.count == 4 || candidate.count == 6,
              candidate.allSatisfy({ $0.isNumber }) else { return false }
        if Set(candidate).count == 1 { return false }
        if candidate.count == 4, let year = Int(candidate), year >= 1900 && year <= 2099 {
            return false
        }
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
