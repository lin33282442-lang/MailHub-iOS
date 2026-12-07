import Foundation

/// 接码文件里的一条：手机号 + 接码链接
struct PhoneLink: Codable, Hashable, Identifiable {
    var id: String { phone }
    let phone: String
    let url: String
}

/// 一个店铺的注册资料（对齐 PC 端「注册资料表格生成工具」的 5 行块）
struct RegistrationProfile: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var index: Int = 0
    var name: String = ""          // 姓名：从邮箱前缀拆驼峰生成
    var storeName: String = ""     // 店铺名：邮箱前 8 位 + 2 随机字母 + 2 随机数字
    var email: String = ""
    var zip: String = ""
    var phone: String = ""
    var smsURL: String = ""
    var mailCode: String = ""      // 邮箱验证码
    var phoneCode: String = ""     // 手机验证码
}

enum AuxFileKind {
    case mailAccounts
    case phoneLinks
    case zipCodes
}

/// 资料生成规则，逐条复刻自参考工具（PyInstaller 内嵌脚本）
enum ProfileGenerator {

    // MARK: - 姓名：在邮箱前缀的每个大写字母处分割，段与段之间换行（"加空行"）
    // BuenaSzczurek089@example.com -> "Buena\nSzczurek"
    // 全小写前缀（loducabran6206@example.com）没有大写切分点，按 6:4 拆成两段 -> "Loduca\nBran"

    static func nameFromEmail(_ email: String) -> String {
        let parts = namePartsFromEmail(email)
        return parts.isEmpty ? email : parts.joined(separator: "\n")
    }

    /// 邮箱前缀 → 姓名各段
    static func namePartsFromEmail(_ email: String) -> [String] {
        var local = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? email
        local = regexReplace(#"\d+$"#, in: local, with: "")

        // 先按 [._\-+]+ 切段，再在每段的大写字母边界处断开
        let joined = regexReplace("[._\\-+]+", in: local, with: "\u{1}")
        var words: [String] = []
        for seg in joined.split(separator: "\u{1}", omittingEmptySubsequences: true) {
            var t = regexReplace("([A-Z]+)([A-Z][a-z])", in: String(seg), with: "$1 $2")
            t = regexReplace("([a-z])([A-Z])", in: t, with: "$1 $2")
            words.append(contentsOf: t.split(separator: " ").map(String.init).filter { !$0.isEmpty })
        }
        var parts = words.map { $0.capitalized }
        if parts.count == 1, let only = parts.first {
            parts = splitSingleToken(only)
        }
        if parts.isEmpty {
            return local.isEmpty ? [] : [local.capitalized]
        }
        return parts
    }

    /// 只有一个词时的兜底：全字母、长度够，就按 6:4 拆成「名 / 姓」两段
    static func splitSingleToken(_ token: String) -> [String] {
        let chars = Array(token)
        guard chars.count >= 7, chars.count <= 24,
              chars.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [token] }
        var cut = Int((Double(chars.count) * 0.6).rounded())
        cut = min(max(cut, 4), chars.count - 4)
        guard cut > 0, cut < chars.count else { return [token] }
        return [String(chars[0..<cut]).capitalized, String(chars[cut...]).capitalized]
    }

    /// 姓名拆分后的各行（兼容旧版以空格存储的资料；单词姓名自动拆两段）
    static func nameParts(_ name: String) -> [String] {
        let raw = name.components(separatedBy: .newlines)
            .flatMap { $0.split(separator: " ").map(String.init) }
            .filter { !$0.isEmpty }
        if raw.count == 1, let only = raw.first { return splitSingleToken(only) }
        return raw
    }

    // MARK: - 店铺名：邮箱前 8 位 + 随机 2 小写字母 + 随机 2 位数字
    // 首字母大写：导入时邮箱被统一转成小写，直接用前 8 位会得到 goodpastqz42
    // 这种全小写的名字，看起来不像店名；capitalized 后是 Goodpastqz42

    static func makeStoreName(_ email: String) -> String {
        let local = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? email
        let cleaned = String(local.unicodeScalars.filter { v in
            (v.value >= 48 && v.value <= 57) ||
            (v.value >= 65 && v.value <= 90) ||
            (v.value >= 97 && v.value <= 122)
        }.map { Character($0) })
        let base = cleaned.isEmpty ? "Shop" : String(cleaned.prefix(8)).capitalized
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        let letters = (0..<2).compactMap { _ in alphabet.randomElement() }.map(String.init).joined()
        return base + letters + String(Int.random(in: 10...99))
    }

    /// 旧版本生成的店铺名全是小写（因为导入时邮箱被转小写）。
    /// 前缀里有字母的，重新生成一次把首字母补成大写；纯数字前缀不动，避免每次重建都换名字。
    static func storeNameIsFlatLowercase(_ name: String, email: String) -> Bool {
        guard !name.isEmpty, name == name.lowercased() else { return false }
        let local = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? email
        return local.unicodeScalars.contains { $0.value >= 97 && $0.value <= 122 }
    }

    // MARK: - 接码文件：手机号 + http 链接

    /// 接码行：`手机号----https://…`。
    ///
    /// 号码优先取链接前面那一段（纯数字、8~15 位）——平台上除了 13x/18x/19x，
    /// 还会出现 12x 开头的 11 位号，只认 `1[3-9]` 会把整条丢掉，
    /// 后面的号就会顺次前移一格，和邮箱全部错位。
    static func parsePhoneLinks(_ text: String) -> [PhoneLink] {
        var result: [PhoneLink] = []
        var seen = Set<String>()
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let line = cleanLine(String(rawLine))
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let urlRange = line.range(of: "https?://[^\\s,，|]+", options: .regularExpression)
            else { continue }
            let url = String(line[urlRange])
            let head = String(line[line.startIndex..<urlRange.lowerBound])
            let phone = firstDigitsToken(head)
                ?? firstCapture(#"(?<!\d)1\d{10}(?!\d)"#, in: line)   // 兜底：行内任意 11 位号
                ?? ""
            guard !phone.isEmpty else { continue }
            // 只有号码 + 链接都重复才算重复行：只按号码去重会挤掉位置、导致错位
            let key = phone + "|" + url
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(PhoneLink(phone: phone, url: url))
        }
        return result
    }

    /// 从「12515341942----」这类前缀里取第一段纯数字（8~15 位）
    private static func firstDigitsToken(_ text: String) -> String? {
        for token in text.split(whereSeparator: { !$0.isNumber }) {
            if token.count >= 8 && token.count <= 15 && token.allSatisfy({ $0.isASCII }) {
                return String(token)
            }
        }
        return nil
    }

    // MARK: - 邮编库：每行 5 位数字（或 ZIP+4）

    static func parseZipCodes(_ text: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let z = cleanLine(String(rawLine))
            guard z.range(of: #"^\d{5}(-\d{4})?$"#, options: .regularExpression) != nil else { continue }
            if seen.contains(z) { continue }
            seen.insert(z)
            result.append(z)
        }
        return result
    }

    // MARK: - 按内容自动识别文件类型（工具支持「拖入 TXT 自动识别」）

    static func detect(_ text: String, filename: String) -> AuxFileKind {
        let lines = text.split(whereSeparator: { $0.isNewline }).prefix(30).map(String.init)
        let mailLike = lines.filter { $0.contains("@") && ($0.contains("----") || $0.contains("\t")) }.count
        let httpLike = lines.filter { $0.lowercased().contains("http") }.count
        let zipLike = lines.filter { line in
            let z = cleanLine(line)
            return z.count == 5 && z.allSatisfy { $0.isNumber }
        }.count

        if mailLike > 0 { return .mailAccounts }
        if httpLike > 0 { return .phoneLinks }
        if zipLike > 0 { return .zipCodes }
        let lower = filename.lowercased()
        if lower.contains("邮编") || lower.contains("zip") { return .zipCodes }
        if lower.contains("接码") || lower.contains("sms") { return .phoneLinks }
        return .mailAccounts
    }

    // MARK: - 工具

    private static func cleanLine(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
         .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
    }

    private static func regexReplace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
