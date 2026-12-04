import Foundation

/// 邮件原文 → 可读正文。
///
/// 之前 IMAP 通道只按「顶层邮件头」判断 Content-Transfer-Encoding，
/// 但真实邮件（Vinted / 各类验证码邮件）几乎都是 `multipart/alternative`：
/// 顶层是 7bit，验证码所在的 part 才带 base64 或 quoted-printable。
/// 结果正文里全是 base64 乱码，验证码自然「找不到」。
/// 这里按 MIME 树逐层展开，每个 part 用**它自己的**编码与字符集解码。
enum MIMEDecoder {

    /// 主入口：把整封邮件（含头部）转成纯文本
    static func bodyText(from raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let text = entityText(from: normalized, depth: 0)
        return tidy(text)
    }

    // MARK: - 递归解析一个 MIME 实体

    private static func entityText(from entity: String, depth: Int) -> String {
        guard depth < 8 else { return "" }

        var headerBlock = ""
        var content = entity
        if let separator = entity.range(of: "\n\n") {
            headerBlock = String(entity[..<separator.lowerBound])
            content = String(entity[separator.upperBound...])
        }

        let contentType = headerValue("Content-Type", in: headerBlock)
        let encoding = headerValue("Content-Transfer-Encoding", in: headerBlock)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let charset = parameter("charset", in: contentType) ?? "utf-8"
        let lowerType = contentType.lowercased()

        // 1) multipart/*：按 boundary 拆子 part，逐个递归
        if lowerType.hasPrefix("multipart/"),
           let boundary = parameter("boundary", in: contentType), !boundary.isEmpty {
            let parts = split(content, byBoundary: boundary)
            var texts: [String] = []
            for part in parts {
                let sub = entityText(from: part, depth: depth + 1)
                let trimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { texts.append(trimmed) }
            }
            return texts.joined(separator: "\n")
        }

        // 2) 普通实体：先按传输编码还原字节，再按字符集转字符串
        var decoded: String
        if encoding.contains("base64") {
            let cleaned = content.filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else {
                return ""
            }
            decoded = string(from: data, charset: charset)
            // base64 解出来可能还是一层 multipart（很少见，但确实有）
            if decoded.lowercased().contains("content-type:") && decoded.contains("boundary=") {
                return entityText(from: decoded, depth: depth + 1)
            }
        } else if encoding.contains("quoted-printable") {
            decoded = string(from: decodeQuotedPrintable(content), charset: charset)
        } else {
            decoded = content
        }

        if lowerType.contains("text/html") {
            return stripHTML(decoded)
        }
        if lowerType.isEmpty || lowerType.contains("text/plain") {
            return decoded
        }
        // image/*、application/* 等附件直接丢掉
        return ""
    }

    // MARK: - multipart 拆分

    private static func split(_ content: String, byBoundary boundary: String) -> [String] {
        let delimiter = "--" + boundary
        var parts: [String] = []
        var current: [String] = []
        var started = false

        for line in content.components(separatedBy: "\n") {
            let trimmed = line.hasSuffix("\r") ? String(line.dropLast()) : line
            if trimmed == delimiter || trimmed.hasPrefix(delimiter) {
                if trimmed.hasPrefix(delimiter + "--") {
                    // 结束边界
                    if started, !current.isEmpty { parts.append(current.joined(separator: "\n")) }
                    current = []
                    break
                }
                if started, !current.isEmpty { parts.append(current.joined(separator: "\n")) }
                current = []
                started = true
            } else if started {
                current.append(line)
            }
        }
        if !current.isEmpty { parts.append(current.joined(separator: "\n")) }
        return parts
    }

    // MARK: - 编码 / 字符集

    private static func decodeQuotedPrintable(_ text: String) -> Data {
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x3D { // '='
                // 软换行 "=\n" / "=\r\n"
                if i + 1 < bytes.count, bytes[i + 1] == 0x0A {
                    i += 2
                    continue
                }
                if i + 2 < bytes.count, bytes[i + 1] == 0x0D, bytes[i + 2] == 0x0A {
                    i += 3
                    continue
                }
                if i + 2 < bytes.count,
                   let high = hexValue(bytes[i + 1]), let low = hexValue(bytes[i + 2]) {
                    out.append(high << 4 | low)
                    i += 3
                    continue
                }
            }
            out.append(b)
            i += 1
        }
        return Data(out)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30            // 0-9
        case 0x41...0x46: return byte - 0x41 + 10       // A-F
        case 0x61...0x66: return byte - 0x61 + 10       // a-f
        default: return nil
        }
    }

    private static func string(from data: Data, charset: String) -> String {
        let cs = charset.lowercased()
        if cs.contains("utf-8") || cs.contains("utf8") {
            if let s = String(data: data, encoding: .utf8) { return s }
        }
        if cs.contains("8859") || cs.contains("latin") || cs.contains("1252") || cs.contains("windows") {
            if let s = String(data: data, encoding: .windowsCP1252) { return s }
        }
        if cs.contains("gb2312") || cs.contains("gbk") || cs.contains("gb18030") {
            let enc = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            if let s = String(data: data, encoding: String.Encoding(rawValue: enc)) { return s }
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - 头部解析

    /// 取头部字段值，自动拼接折行（续行以空格/Tab 开头）
    private static func headerValue(_ key: String, in headerBlock: String) -> String {
        guard !headerBlock.isEmpty else { return "" }
        var collected: [String] = []
        var capturing = false
        for rawLine in headerBlock.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if capturing { collected.append(line.trimmingCharacters(in: .whitespaces)) }
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, String(parts[0]).trimmingCharacters(in: .whitespaces)
                .caseInsensitiveCompare(key) == .orderedSame {
                capturing = true
                collected = [String(parts[1]).trimmingCharacters(in: .whitespaces)]
            } else {
                capturing = false
            }
        }
        return collected.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从 Content-Type 里取参数，如 boundary="abc" / charset=utf-8
    private static func parameter(_ name: String, in contentType: String) -> String? {
        let pattern = "(?i)" + name + #"\s*=\s*("([^"]*)"|[^;\s]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: contentType,
                                           range: NSRange(contentType.startIndex..., in: contentType))
        else { return nil }
        let ns = contentType as NSString
        let quoted = match.range(at: 2)
        let value = quoted.location != NSNotFound ? ns.substring(with: quoted) : ns.substring(with: match.range(at: 1))
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - HTML 清理

    private static func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "(?is)<(script|style).*?</\\1>",
                                         with: "", options: .regularExpression)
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
        // 常见数字实体（&#8203; 这类零宽字符会插在验证码中间）
        text = text.replacingOccurrences(of: "&#8203;", with: "")
        text = text.replacingOccurrences(of: "&#x200B;", with: "")
        text = text.replacingOccurrences(of: "&zwnj;", with: "")
        return text
    }

    /// 压掉连续空行，避免正则跨段落乱匹配
    private static func tidy(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        s = s.replacingOccurrences(of: "\u{200B}", with: "")
        while s.contains("\n\n\n") {
            s = s.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
