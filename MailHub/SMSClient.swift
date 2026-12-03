import Foundation

enum SMSError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case network(Error)
    case empty

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "接码链接无效"
        case .http(let code, let body): return "接码接口 HTTP \(code): \(String(body.prefix(160)))"
        case .network(let e): return "连接接码接口失败: \(e.localizedDescription)"
        case .empty: return "接码接口返回空内容"
        }
    }
}

struct SMSResult {
    let code: String       // 提取到的验证码；无短信时为 "暂无短信"
    let raw: String        // 原始文本（用于日志）
    let hasCode: Bool
}

/// 接码链接：GET 返回纯文本短信内容，从中提取手机验证码。
/// 规则复刻自参考工具 extract_sms_code：关键词就近 → 关键词邻域混合码 → 独立 6 位 → 独立 4~8 位。
enum SMSClient {

    static func result(for urlString: String) async throws -> SMSResult {
        let raw = try await fetchText(urlString)
        let code = extractCode(from: raw)
        return SMSResult(code: code ?? "暂无短信", raw: raw, hasCode: code != nil)
    }

    static func fetchText(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw SMSError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpMethod = "GET"
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64)", forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SMSError.network(error)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw SMSError.http(status, String(data: data, encoding: .utf8) ?? "")
        }
        guard !data.isEmpty,
              let text = decode(data),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SMSError.empty
        }
        return text
    }

    private static func decode(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        for enc in [String.Encoding(rawValue: 0x80000632), String.Encoding(rawValue: 0x80000421)] {
            if let s = String(data: data, encoding: enc) { return s }
        }
        return nil
    }

    // MARK: - 短信验证码提取

    static func extractCode(from text: String) -> String? {
        guard !text.isEmpty else { return nil }

        // 1) 关键词 + 就近 4~8 位数字（最可靠）
        let kwDigit = #"(?i)(?:verification\s*code|security\s*code|confirmation\s*code|login\s*code|one[\s\-]*time\s*(?:code|password)|your\s*code|code\s*(?:is|:|：)|otp|passcode|pin|g-?code|验证码|校验码|动态码|确认码|验证碼)[^0-9A-Za-z]{0,20}([0-9]{4,8})"#
        for value in captures(kwDigit, in: text) where isValidCode(value) {
            return value
        }

        // 2) 关键词前后 25 字符内的字母数字混合码（必须同时含数字和字母）
        let kw = #"(?i)(验证码|校验码|动态码|确认码|验证|code|otp|pin|passcode)"#
        if let regex = try? NSRegularExpression(pattern: kw) {
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let lo = max(0, match.range.location - 25)
                let hi = min(ns.length, match.range.location + match.range.length + 25)
                let seg = ns.substring(with: NSRange(location: lo, length: max(0, hi - lo)))
                for candidate in captures(#"(?<![0-9A-Za-z])([A-Z0-9]{5,8})(?![0-9A-Za-z])"#, in: seg) {
                    if candidate.rangeOfCharacter(from: .decimalDigits) != nil,
                       candidate.rangeOfCharacter(from: .letters) != nil {
                        return candidate
                    }
                }
            }
        }

        // 3) 独立 6 位数字优先
        for value in captures(#"(?<![0-9A-Za-z])([0-9]{6})(?![0-9A-Za-z])"#, in: text)
            where isValidCode(value) {
            return value
        }
        // 4) 兜底：独立 4~8 位数字
        for value in captures(#"(?<![0-9A-Za-z])([0-9]{4,8})(?![0-9A-Za-z])"#, in: text)
            where isValidCode(value) {
            return value
        }
        return nil
    }

    private static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: text) else { continue }
            out.append(String(text[range]))
        }
        return out
    }

    private static func isValidCode(_ s: String) -> Bool {
        if s.count == 4, let year = Int(s), year >= 1900 && year <= 2099 { return false }
        if Set(s).count == 1 { return false }
        return true
    }
}
