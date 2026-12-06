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

/// 一次取码尝试的结果分类
enum SMSPhase {
    case code(String)      // 拿到验证码
    case noSMS            // 接口正常，但短信还没到（"暂无短信"）
    case limited          // 接码平台限流（请求太频繁）
    case unparsed(String) // 有内容但没识别出验证码 / 链接失效，原文带回日志
}

struct SMSFetch {
    let phase: SMSPhase
    let raw: String
    let tries: Int
    let waited: TimeInterval
}

/// 接码链接：GET 返回纯文本短信内容（形如「【Vinted【US】】你的验证码是 123456」，
/// 没收到时返回「暂无短信，到期时间：…」）。
///
/// 取不到码的两个真实原因，这里都处理了：
/// 1) 短信比手速慢——码晚到几十秒很正常，所以改成「边等边重试」，出码立刻返回；
/// 2) 点太勤会被平台限流——识别到「频繁 / too many / 429」就退避，并明确提示等多久。
enum SMSClient {

    /// 轮询取码：默认最多等 45 秒，每 6 秒看一次，出码即返回
    static func poll(urlString: String,
                     maxWait: TimeInterval = 45,
                     interval: TimeInterval = 6,
                     onProgress: ((String) -> Void)? = nil) async -> SMSFetch {
        let start = Date()
        var tries = 0
        var lastRaw = ""
        var lastPhase: SMSPhase = .noSMS
        var limitedHits = 0

        while Date().timeIntervalSince(start) < maxWait {
            tries += 1
            let elapsed = Int(Date().timeIntervalSince(start))
            onProgress?(tries == 1 ? "正在取码…" : "等待短信…已等 \(elapsed) 秒")

            do {
                let raw = try await fetchText(urlString)
                lastRaw = raw
                switch classify(raw) {
                case .code(let c):
                    return SMSFetch(phase: .code(c), raw: raw, tries: tries,
                                    waited: Date().timeIntervalSince(start))
                case .limited:
                    limitedHits += 1
                    lastPhase = .limited
                    // 连撞两次限流就收手，别把链接拖进更长的冷却
                    if limitedHits >= 2 {
                        return SMSFetch(phase: .limited, raw: raw, tries: tries,
                                        waited: Date().timeIntervalSince(start))
                    }
                    try? await Task.sleep(nanoseconds: UInt64(interval * 2 * 1_000_000_000))
                    continue
                case .noSMS:
                    lastPhase = .noSMS
                case .unparsed(let text):
                    // 有返回但解析不出来：格式变了或链接失效，直接返回让用户看日志
                    return SMSFetch(phase: .unparsed(text), raw: raw, tries: tries,
                                    waited: Date().timeIntervalSince(start))
                }
            } catch {
                if case SMSError.http(let code, let body) = error {
                    lastRaw = body
                    if code == 429 {
                        limitedHits += 1
                        lastPhase = .limited
                        if limitedHits >= 2 {
                            return SMSFetch(phase: lastPhase, raw: body, tries: tries,
                                            waited: Date().timeIntervalSince(start))
                        }
                    } else if code == 403 {
                        // Cloudflare 挑战页：重试也不会变，直接报出来
                        return SMSFetch(phase: .unparsed("HTTP 403（被 Cloudflare 拦了）"),
                                        raw: body, tries: tries,
                                        waited: Date().timeIntervalSince(start))
                    } else {
                        lastPhase = .unparsed("HTTP \(code) \(String(body.prefix(120)))")
                    }
                } else if case SMSError.empty = error {
                    lastPhase = .noSMS
                } else {
                    lastPhase = .unparsed("网络错误：\(error.localizedDescription)")
                }
            }

            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }

        return SMSFetch(phase: lastPhase, raw: lastRaw, tries: tries,
                        waited: Date().timeIntervalSince(start))
    }

    static func classify(_ text: String) -> SMSPhase {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .noSMS }
        let lower = trimmed.lowercased()

        // 新接码平台（api1997 等）用状态前缀：
        //   no|该号将于…到期，暂时未有邮件…   → 还没短信，继续等
        //   yes|/ok| 后面才是短信正文
        let markedNo = lower.hasPrefix("no|") || lower.hasPrefix("no:") || lower.hasPrefix("none|")
        let markedYes = lower.hasPrefix("yes|") || lower.hasPrefix("ok|") || lower.hasPrefix("ok:")

        // 先整体试取码（日期时间已在 extractCode 里整段剥掉，不会误判）
        if let code = extractCode(from: trimmed) { return .code(code) }

        if markedNo { return .noSMS }
        if markedYes {
            // 明确有短信却抠不出码：多半模板变了，把正文带回去进日志
            let body = trimmed.split(separator: "|", maxSplits: 1).last.map(String.init) ?? trimmed
            let cleaned = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? .noSMS : .unparsed(cleaned)
        }

        if text.contains("暂无短信") || text.contains("暂时未有") || text.contains("未有邮件")
            || text.contains("未收到") || text.contains("试试重发")
            || lower.contains("no sms") || lower.contains("no message")
            || lower.contains("waiting") || lower.contains("not received") {
            return .noSMS
        }
        if text.contains("频繁") || lower.contains("too frequent")
            || lower.contains("too many") || lower.contains("rate limit") {
            return .limited
        }
        return .unparsed(trimmed)
    }

    static func fetchText(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else { throw SMSError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/plain,text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
                         forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9,zh-CN;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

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

    /// 从接口原文里抠出验证码。顺序：关键词在前 → 关键词在后 → 混合码 → 独立 6 位 → 独立 4~8 位。
    /// 先剥 HTML 标签、解实体，避免 `<b>123456</b>` 这种写法把数字粘在标签上。
    static func extractCode(from raw: String) -> String? {
        let text = stripDateTime(plainText(raw))
        guard !text.isEmpty else { return nil }

        // 1) 强信号：关键词后面紧跟 4~8 位数字。
        //    这里单独认 code / activation code，因为不少平台写成
        //    「Please enter your vented activation code2012」——码和 code 之间连空格都没有，
        //    而且 2012 这种四位数字长得像年份，不能走「排除年份」那套弱规则。
        //    末尾的 (?![0-9]) 防止把 11 位手机号截成 8 位当码。
        let strong = #"(?i)(?:activation\s*code|verification\s*code|security\s*code|confirmation\s*code|login\s*code|one[\s\-]*time\s*(?:code|password)|your\s*code|\bcode|\botp|\bpasscode|\bpin\b|\bg-?code|验证码|校验码|动态码|确认码|验证碼)[^0-9A-Za-z]{0,20}([0-9]{4,8})(?![0-9])"#
        for value in captures(strong, in: text) where isKeywordCode(value) {
            return value
        }

        // 2) 关键词在后：123456 is your Vinted verification code（Vinted 短信就是这种语序）
        let digitKw = #"(?<![0-9A-Za-z])([0-9]{4,8})(?![0-9A-Za-z])[^0-9A-Za-z]{0,25}(?:verification\s*code|security\s*code|is\s+your|one[\s\-]*time|otp|验证码|校验码|动态码)"#
        for value in captures(digitKw, in: text) where isValidCode(value) {
            return value
        }

        // 3) 关键词前后 25 字符内的字母数字混合码（必须同时含数字和字母）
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

        // 4) 独立 6 位数字优先
        for value in captures(#"(?<![0-9A-Za-z])([0-9]{6})(?![0-9A-Za-z])"#, in: text)
            where isValidCode(value) {
            return value
        }
        // 5) 兜底：独立 4~8 位数字（排除日期 / 时间 / 年份这种带分隔符的）
        for value in captures(#"(?<![0-9A-Za-z:\-/])([0-9]{4,8})(?![0-9A-Za-z:\-/])"#, in: text)
            where isValidCode(value) {
            return value
        }
        return nil
    }

    /// 去掉 HTML 标签 / 解常见实体 / 去零宽字符 / 折叠空白；纯文本接口原样返回
    static func plainText(_ raw: String) -> String {
        var s = raw
        // 短信里常带短链，链接里的数字会冒充验证码，先整段拿掉
        s = s.replacingOccurrences(of: "(?i)https?://\\S+", with: " ", options: .regularExpression)
        if s.contains("<") || s.contains("&") {
            s = s.replacingOccurrences(of: "(?is)<script.*?</script>", with: " ", options: .regularExpression)
            s = s.replacingOccurrences(of: "(?is)<style.*?</style>", with: " ", options: .regularExpression)
            s = s.replacingOccurrences(of: "(?i)</(p|div|tr|td|li|h[1-6])>", with: "\n", options: .regularExpression)
            s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                            "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
            for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        }
        s = s.replacingOccurrences(of: "\u{200B}", with: "")
        s = s.replacingOccurrences(of: "\u{200C}", with: "")
        s = s.replacingOccurrences(of: "\u{200D}", with: "")
        s = s.replacingOccurrences(of: "\u{FEFF}", with: "")
        s = s.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 日期 / 时间片段整段拿掉，避免被当成验证码。
    /// 接码页常写「该号将于 2027-02-17 00:00:00 到期」，而 8 位紧凑日期
    /// （20270217）正好落进「4~8 位数字」规则里，是误判最多的一种。
    static func stripDateTime(_ s: String) -> String {
        var t = s
        let patterns = [
            // 2027-02-17 10:22:31（紧凑到秒）
            #"\b(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?:[01]\d|2[0-3])\d{4}\b"#,
            // 20270217
            #"\b(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\b"#,
            // 2027-02-17 / 2027/2/17 / 2027.02.17 / 2027年2月17日
            #"\d{4}\s*[-/.年]\s*\d{1,2}\s*[-/.月]\s*\d{1,2}\s*日?"#,
            // 10:22 / 10:22:31
            #"\b\d{1,2}\s*:\s*\d{2}(?:\s*:\s*\d{2})?\b"#,
        ]
        for p in patterns {
            t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        return t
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

    /// 关键词紧邻得到的码：语境已经足够确定，只排掉 0000/1111 这类占位串，
    /// 不再按年份过滤——四位验证码本身可能就是 2012 这种「像年份」的数字。
    private static func isKeywordCode(_ s: String) -> Bool {
        if Set(s).count == 1 { return false }
        return true
    }

    private static func isValidCode(_ s: String) -> Bool {
        if s.count == 4, let year = Int(s), year >= 1900 && year <= 2099 { return false }
        if Set(s).count == 1 { return false }
        return true
    }
}
