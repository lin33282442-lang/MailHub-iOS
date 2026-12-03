import Foundation
import Network

private final class Flag {
    private let lock = NSLock()
    private var value = false
    func setIfFirst() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }
}

enum IMAPError: LocalizedError {
    case notConnected
    case timeout
    case connection(Error)
    case authFailed(String)
    case commandFailed(String)
    case disconnected

    var errorDescription: String? {
        switch self {
        case .notConnected: return "未连接服务器"
        case .timeout: return "连接或读取超时（20 秒无响应）"
        case .connection(let error): return "网络连接失败：\(describe(error))"
        case .authFailed(let detail): return "认证失败: \(clean(detail))"
        case .commandFailed(let detail): return "命令失败: \(clean(detail))"
        case .disconnected: return "连接已断开"
        }
    }

    /// 截取服务器响应里的关键片段，避免整段 base64 刷屏
    private func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(180))
    }

    /// Network.framework 的错误 localizedDescription 常常只有 "The operation couldn't be completed"，
    /// 这里补上 domain/code，便于判断是 DNS、TLS 还是端口被拒。
    private func describe(_ error: Error) -> String {
        let ns = error as NSError
        let base = error.localizedDescription
        let detail = "\(ns.domain) code=\(ns.code)"
        return "\(base) [\(detail)] \(String(describing: error))"
    }
}

/// 基于 Network.framework 的轻量 IMAP 客户端。
/// 支持 PLAIN/LOGIN 认证、INBOX 邮件头拉取（UID/FROM/SUBJECT/DATE/SIZE）。
/// 不依赖任何第三方库，便于在 GitHub Actions 的干净环境编译。
final class IMAPClient {
    private var connection: NWConnection?
    private var buffer = Data()
    private var tag: UInt64 = 0
    private let queue = DispatchQueue(label: "com.mailhub.imap", qos: .userInitiated)

    private let host: String
    private let port: UInt16
    private let timeout: TimeInterval

    init(host: String, port: UInt16, timeout: TimeInterval = 20) {
        self.host = host
        self.port = port
        self.timeout = timeout
    }

    // MARK: - 连接

    func connect() async throws {
        let parameters = NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: port))
        let connection = NWConnection(to: endpoint, using: parameters)
        self.connection = connection

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let finished = Flag()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                guard finished.setIfFirst() else { return }
                continuation.resume(throwing: IMAPError.timeout)
            }
            timer.resume()

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard finished.setIfFirst() else { return }
                    timer.cancel()
                    continuation.resume()
                case .failed(let error), .waiting(let error):
                    guard finished.setIfFirst() else { return }
                    timer.cancel()
                    continuation.resume(throwing: IMAPError.connection(error))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        // 读取服务器 greeting（可能多行）
        _ = try await readLine()
    }

    func login(user: String, password: String) async throws {
        let response = try await run("LOGIN \"\(escape(user))\" \"\(escape(password))\"")
        if response.contains(" NO ") || response.contains(" BAD ") {
            throw IMAPError.authFailed(response)
        }
    }

    /// OAuth2 (XOAUTH2) 认证。Hotmail/Outlook/Gmail 必须用此方式。
    func loginOAuth2(user: String, token: String) async throws {
        // SASL XOAUTH2 初始响应格式：user=<email>\x01auth=Bearer <token>\x01\x01
        let raw = "user=\(user)\u{01}auth=Bearer \(token)\u{01}\u{01}"
        let encoded = Data(raw.utf8).base64EncodedString()
        let response = try await run("AUTHENTICATE XOAUTH2 \(encoded)")
        if response.contains(" NO ") || response.contains(" BAD ") {
            throw IMAPError.authFailed(response)
        }
    }

    func select(_ mailbox: String = "INBOX") async throws {
        _ = try await run("SELECT \"\(escape(mailbox))\"")
    }

    /// 拉取最近 limit 封邮件的头部信息。
    func fetchHeaders(limit: Int = 50) async throws -> [FetchedHeader] {
        let search = try await run("UID SEARCH ALL")
        let uids = parseSearch(search).suffix(limit)
        guard !uids.isEmpty else { return [] }

        let uidSet = uids.map(String.init).joined(separator: ",")
        let fetch = try await run("UID FETCH \(uidSet) (UID RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM TO SUBJECT DATE)])")
        return parseFetch(fetch)
    }

    /// 拉取最近若干封邮件的完整正文（UID + 日期 + 全文）。
    /// 同时扫描收件箱和垃圾箱（验证码邮件常被丢进垃圾箱，参考工具亦如此）。
    func fetchBodies(limit: Int = 15) async throws -> [FetchedMail] {
        let folders = ["INBOX", "Junk", "Junk Email", "垃圾邮件"]
        var results: [FetchedMail] = []
        var scannedAny = false

        for folder in folders {
            // 文件夹不存在时 SELECT 会失败，跳过即可
            do {
                _ = try await run("SELECT \"\(escape(folder))\"")
            } catch {
                continue
            }
            scannedAny = true
            let search = try await run("UID SEARCH ALL")
            let uids = parseSearch(search).suffix(limit).reversed()
            for uid in uids {
                let response = try await run("UID FETCH \(uid) (UID RFC822.SIZE BODY.PEEK[])")
                if let mail = parseMail(response, uid: uid) {
                    results.append(mail)
                }
            }
        }

        if !scannedAny { throw IMAPError.commandFailed("无任何可访问的邮件文件夹") }
        return results
    }

    func logout() async throws {
        _ = try? await run("LOGOUT")
        connection?.cancel()
        connection = nil
    }

    // MARK: - 底层协议

    private func run(_ command: String) async throws -> String {
        guard connection != nil else { throw IMAPError.notConnected }
        tag += 1
        let currentTag = "A\(tag)"
        try await send("\(currentTag) \(command)\r\n")

        var output = ""
        while true {
            let line = try await readLine()
            output += line + "\n"
            if line.hasPrefix("\(currentTag) OK") {
                return output
            }
            if line.hasPrefix("\(currentTag) NO") || line.hasPrefix("\(currentTag) BAD") {
                throw IMAPError.commandFailed(line)
            }
        }
    }

    private func send(_ text: String) async throws {
        guard let connection else { throw IMAPError.notConnected }
        let data = Data(text.utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// 读取一行，自动处理 IMAP literal：行尾形如 {123} 时，把随后的 123 字节并入该行。
    private func readLine() async throws -> String {
        while true {
            if let range = findCRLF(in: buffer) {
                let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                var line = String(decoding: lineData, as: UTF8.self)

                if let literalLength = trailingLiteralLength(in: line) {
                    while buffer.count < literalLength {
                        try await receiveMore()
                    }
                    let literal = buffer.subdata(in: buffer.startIndex..<(buffer.startIndex + literalLength))
                    buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + literalLength))
                    line += "\n" + (String(decoding: literal, as: UTF8.self))
                    // 吃掉 literal 后的 CRLF
                    if let tailRange = findCRLF(in: buffer) {
                        buffer.removeSubrange(tailRange)
                    }
                }
                return line
            }
            try await receiveMore()
        }
    }

    private func receiveMore() async throws {
        guard let connection else { throw IMAPError.notConnected }
        let data: Data? = try await withCheckedThrowingContinuation { continuation in
            let finished = Flag()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                guard finished.setIfFirst() else { return }
                timer.cancel()
                continuation.resume(throwing: IMAPError.timeout)
            }
            timer.resume()

            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, _, error in
                guard finished.setIfFirst() else { return }
                timer.cancel()
                if let error {
                    continuation.resume(throwing: IMAPError.connection(error))
                } else {
                    continuation.resume(returning: content)
                }
            }
        }
        guard let data, !data.isEmpty else { throw IMAPError.disconnected }
        buffer.append(data)
    }

    private func findCRLF(in data: Data) -> Range<Data.Index>? {
        var i = data.startIndex
        let end = data.endIndex
        while i < end {
            if data[i] == 13, i + 1 < end, data[i + 1] == 10 {
                return i..<(i + 2)
            }
            i += 1
        }
        return nil
    }

    private func trailingLiteralLength(in line: String) -> Int? {
        guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else { return nil }
        let inside = line[line.index(after: open)..<line.index(before: line.endIndex)]
        return Int(inside)
    }

    private func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - 解析

    private func parseSearch(_ text: String) -> [UInt32] {
        text.split(separator: "\n")
            .filter { $0.hasPrefix("* SEARCH") }
            .flatMap { $0.dropFirst(8).split(separator: " ") }
            .compactMap { UInt32($0) }
    }

    private func parseFetch(_ text: String) -> [FetchedHeader] {
        var results: [FetchedHeader] = []
        for block in text.split(separator: "\n") where block.contains(" FETCH ") {
            let uid = extractNumber(after: "UID ", in: String(block))
            let size = extractNumber(after: "RFC822.SIZE ", in: String(block))
            let headerText = String(block)
            let from = headerValue("From", in: headerText)
            let to = headerValue("To", in: headerText)
            let subject = decodeMIME(headerValue("Subject", in: headerText))
            let date = headerValue("Date", in: headerText)
            results.append(FetchedHeader(
                uid: uid ?? 0,
                from: decodeMIME(from),
                to: to,
                subject: subject.isEmpty ? "(无主题)" : subject,
                dateString: date,
                size: size ?? 0
            ))
        }
        return results
    }

    /// 从 UID FETCH 响应中提取邮件原文并解码出正文文本
    private func parseMail(_ text: String, uid: UInt32) -> FetchedMail? {
        // 找到 "BODY[] {n}" 或 "BODY.PEEK[] {n}" 之后的 literal
        // （readLine 已把 literal 并入该行，用 \n 分隔）
        let marker = text.range(of: "BODY.PEEK[]") ?? text.range(of: "BODY[]")
        guard let bodyMarker = marker else { return nil }
        var body = String(text[bodyMarker.upperBound...])
        // 跳过 "{123}" 长度标记和紧跟的换行
        if let brace = body.firstIndex(of: "{"), let close = body.firstIndex(of: "}") {
            body = String(body[body.index(after: close)...])
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)

        let subject = decodeMIME(headerValue("Subject", in: text))
        let date = headerValue("Date", in: text)
        let plain = decodeMailBody(body)
        return FetchedMail(uid: uid, subject: subject.isEmpty ? "(无主题)" : subject,
                           dateString: date, body: plain)
    }

    /// 解码邮件正文：处理 Content-Transfer-Encoding（base64 / quoted-printable）与 HTML 标签
    private func decodeMailBody(_ raw: String) -> String {
        // 邮件原文用 CRLF，先统一成 LF，否则 "\n\n" 空行判断永远不命中
        var body = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // 分离头部与正文（第一个空行）
        if let sep = body.range(of: "\n\n") {
            let head = String(body[..<sep.lowerBound])
            let content = String(body[sep.upperBound...])
            let encoding = headerValue("Content-Transfer-Encoding", in: head).lowercased()
            if encoding.contains("base64") {
                let cleaned = content.filter { !$0.isWhitespace }
                if let data = Data(base64Encoded: cleaned) {
                    body = String(data: data, encoding: .utf8)
                        ?? String(decoding: data, as: UTF8.self)
                }
            } else if encoding.contains("quoted-printable") {
                body = decodeQuotedPrintable(content)
            } else {
                body = content
            }
        }
        // 去 HTML 标签
        if body.contains("<") && body.contains(">") {
            body = stripHTML(body)
        }
        return body
    }

    private func decodeQuotedPrintable(_ text: String) -> String {
        var result = ""
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "=",
               let next = text.index(idx, offsetBy: 1, limitedBy: text.endIndex),
               next < text.endIndex {
                let hex = String(text[next...].prefix(2))
                if hex.count == 2, let value = UInt8(hex, radix: 16) {
                    result.append(Character(UnicodeScalar(value)))
                    idx = text.index(next, offsetBy: 2)
                    continue
                }
            }
            result.append(text[idx])
            idx = text.index(after: idx)
        }
        return result
    }

    private func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        let pattern = "<[^>]+>"
        text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return text
    }

    private func extractNumber(after marker: String, in text: String) -> UInt32? {
        guard let range = text.range(of: marker) else { return nil }
        let rest = text[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        return UInt32(digits)
    }

    private func headerValue(_ key: String, in text: String) -> String {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].caseInsensitiveCompare(key) == .orderedSame {
                return String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    private func decodeMIME(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        var result = value
        let pattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="# 
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
        let matches = regex.matches(in: value, range: NSRange(value.startIndex..., in: value))
        for match in matches.reversed() {
            guard let charsetRange = Range(match.range(at: 1), in: value),
                  let encodingRange = Range(match.range(at: 2), in: value),
                  let bodyRange = Range(match.range(at: 3), in: value) else { continue }
            let charset = String(value[charsetRange])
            let encoding = String(value[encodingRange]).uppercased()
            let body = String(value[bodyRange])
            var data: Data?
            if encoding == "B" {
                data = Data(base64Encoded: body)
            } else {
                let decoded = body.replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "=20", with: " ")
                data = Data(decoded.utf8)
            }
            guard let d = data else { continue }
            let decoded = String(decoding: d, as: UTF8.self)
            let nsString = result as NSString
            let nsRange = match.range
            if nsRange.location + nsRange.length <= nsString.length {
                result = nsString.replacingCharacters(in: nsRange, with: decoded)
            }
            _ = charset
        }
        return result
    }
}

struct FetchedHeader: Identifiable, Hashable {
    var id: UInt32 { uid }
    let uid: UInt32
    let from: String
    let to: String
    let subject: String
    let dateString: String
    let size: UInt32
}

struct FetchedMail: Identifiable, Hashable {
    var id: UInt32 { uid }
    let uid: UInt32
    let subject: String
    let dateString: String
    let body: String
}
