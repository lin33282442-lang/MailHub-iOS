import Foundation
import SwiftUI
import Security

private enum ProfileError: LocalizedError {
    case accountNotFound(String)
    case noCode
    case noCodeDetail(String)
    case bodyUnreadable
    case noSMSLink
    case missingToken(String)

    var errorDescription: String? {
        switch self {
        case .accountNotFound(let email): return "账号池里找不到 \(email)，请重新导入邮箱账号"
        case .noCode: return "最近邮件里未找到验证码"
        case .noCodeDetail(let detail): return "最近邮件里未找到验证码（\(detail)）"
        case .bodyUnreadable: return "取到邮件但正文解码为空，请把「运行日志」截图反馈"
        case .noSMSLink: return "该店铺没有接码链接"
        case .missingToken(let email):
            return "\(email) 没有 OAuth 令牌：微软已停用邮箱密码登录，导入文件要带第 3、4 段（client_id 与 refresh_token）"
        }
    }
}

private enum AuthStageError: LocalizedError {
    case imapConnect(host: String, port: Int, Error)
    case tokenExchange(String, Error)
    case imapLogin(String, Error)
    case bothChannelsFailed(imap: Error, https: Error)

    var errorDescription: String? {
        switch self {
        case .imapConnect(let host, let port, let error):
            return "连接 IMAP 服务器 \(host):\(port) 失败：\(error.localizedDescription)"
        case .tokenExchange(let email, let error):
            return "邮箱 \(email) 换取 access_token 失败：\(error.localizedDescription)"
        case .imapLogin(let email, let error):
            return "邮箱 \(email) 的 IMAP OAuth2 登录失败：\(error.localizedDescription)"
        case .bothChannelsFailed(let imap, let https):
            return "IMAP 993 与 HTTPS 443 均失败。IMAP: \(imap.localizedDescription)；HTTPS: \(https.localizedDescription)"
        }
    }
}

final class AppStore: ObservableObject {
    @Published var accounts: [MailAccount] = []
    @Published var messages: [MailMessage] = []
    @Published var isSyncing = false
    @Published var logText = ""
    /// 外部文件（文件 App 分享 / 文件选择器）待确认的导入结果
    @Published var pendingImport: ImportResult?
    /// 验证码解析状态：邮箱 -> 结果
    @Published var codeResults: [UUID: CodeResult] = [:]
    @Published var parsingCodes: Set<UUID> = []
    /// 一旦检测到 IMAP 993 不可用，后续账号直接走 HTTPS 443，避免每个都等超时
    @Published var httpsOnly = false

    // MARK: 注册资料单页
    @Published var profiles: [RegistrationProfile] = []
    @Published var phoneLinks: [PhoneLink] = []
    @Published var zipCodes: [String] = []
    @Published var busyMailCodes: Set<UUID> = []
    @Published var busyPhoneCodes: Set<UUID> = []
    /// 取码失败的具体原因（key: "uuid|mail" / "uuid|phone"），直接显示在卡片上
    @Published var codeNotes: [String: String] = [:]

    /// 代理信息（host:port:用户名:密码），导出时写进「代理信息」列
    /// 默认留空：安装包不再自带任何 IP，换机后由使用者自己填
    @Published var proxyInfo = ""
    /// IP 刷新链接，导出时写进「刷新URL」列（同样默认留空）
    @Published var refreshURL = ""
    @Published var refreshingIP = false
    @Published var ipRefreshLog = ""
    /// 刷新结果摘要：直接印在「点击刷新」长条上（成功/失败都在这显示）
    @Published var ipRefreshStatus = ""
    /// true 成功 / false 失败 / nil 还没刷过
    @Published var ipRefreshOK: Bool? = nil
    /// 最近一次导出的 xlsx 路径
    @Published var exportURL: URL?
    /// 导出资料后的一行结果提示（不弹窗，直接印在按钮下方）
    @Published var exportNotice = ""

    /// 注册统一密码，不再记录每个邮箱的原始密码
    static let registrationPassword = "lqh100922"

    private let accountsKey = "mailhub.accounts.v1"
    private let profilesKey = "mailhub.profiles.v1"
    private let phoneLinksKey = "mailhub.phonelinks.v1"
    private let zipCodesKey = "mailhub.zipcodes.v1"
    private let codeNotesKey = "mailhub.codenotes.v1"
    private let proxyKey = "mailhub.proxy.v1"
    private let refreshURLKey = "mailhub.refreshurl.v1"
    private let service = "com.mailhub.credentials"

    init() {
        loadAccounts()
        loadProfileData()
        if let p = UserDefaults.standard.string(forKey: proxyKey), !p.isEmpty { proxyInfo = p }
        if let r = UserDefaults.standard.string(forKey: refreshURLKey), !r.isEmpty { refreshURL = r }
        // 检测旧版导入的账号（有 refresh_token 但缺 client_id），需重新导入才能认证
        let legacy = accounts.filter { !$0.oauthToken.isEmpty && $0.clientId.isEmpty }
        if !legacy.isEmpty {
            appendLog("⚠ \(legacy.count) 个旧账号缺少 client_id，请从 TXT/XLSX 重新导入以更新")
        }
    }

    // MARK: - 账号持久化

    /// 把全部密码/令牌打包成两个字典，一次写入 Keychain（3500 账号也不会卡）
    private func loadAccounts() {
        guard let data = UserDefaults.standard.data(forKey: accountsKey),
              let decoded = try? JSONDecoder().decode([MailAccount].self, from: data) else { return }
        let passwords = readSecretMap(for: "passwords")
        let tokens = readSecretMap(for: "tokens")
        accounts = decoded.map { account in
            var a = account
            if let pw = passwords[account.email] { a.password = pw }
            if let token = tokens[account.email] { a.oauthToken = token }
            return a
        }
    }

    private func saveAccounts() {
        var toStore = accounts
        var passwordMap: [String: String] = [:]
        var tokenMap: [String: String] = [:]
        for index in toStore.indices {
            let email = toStore[index].email
            if !toStore[index].password.isEmpty { passwordMap[email] = toStore[index].password }
            if !toStore[index].oauthToken.isEmpty { tokenMap[email] = toStore[index].oauthToken }
            toStore[index].password = ""
            toStore[index].oauthToken = ""
        }
        saveSecretMap(passwordMap, for: "passwords")
        saveSecretMap(tokenMap, for: "tokens")
        guard let data = try? JSONEncoder().encode(toStore) else { return }
        UserDefaults.standard.set(data, forKey: accountsKey)
    }

    func addAccount(_ account: MailAccount) {
        accounts.append(account)
        saveAccounts()
    }

    /// 批量导入：新账号追加，重复账号更新凭据（client_id / refresh_token / 主机）
    /// 返回真正新增的数量；更新不计入新增但会持久化。
    func addAccounts(_ newAccounts: [MailAccount]) -> Int {
        var indexByEmail: [String: Int] = [:]
        for (i, a) in accounts.enumerated() { indexByEmail[a.email.lowercased()] = i }
        var added = 0
        var updated = 0

        for account in newAccounts {
            let key = account.email.lowercased()
            guard !key.isEmpty else { continue }
            if let index = indexByEmail[key] {
                // 已存在：更新凭据字段（修复旧账号缺 client_id 的问题）
                var existing = accounts[index]
                var changed = false
                if existing.clientId != account.clientId && !account.clientId.isEmpty {
                    existing.clientId = account.clientId; changed = true
                }
                if existing.oauthToken != account.oauthToken && !account.oauthToken.isEmpty {
                    existing.oauthToken = account.oauthToken; changed = true
                }
                if existing.password != account.password && !account.password.isEmpty {
                    existing.password = account.password; changed = true
                }
                if existing.host != account.host { existing.host = account.host; changed = true }
                if changed { accounts[index] = existing; updated += 1 }
            } else {
                indexByEmail[key] = accounts.count
                accounts.append(account)
                added += 1
            }
        }
        if added > 0 || updated > 0 { saveAccounts() }
        appendLog("导入完成：新增 \(added) 个，更新 \(updated) 个")
        return added
    }

    func updateAccount(_ account: MailAccount) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        saveAccounts()
    }

    func deleteAccount(_ account: MailAccount) {
        var passwords = readSecretMap(for: "passwords")
        var tokens = readSecretMap(for: "tokens")
        passwords.removeValue(forKey: account.email)
        tokens.removeValue(forKey: account.email)
        saveSecretMap(passwords, for: "passwords")
        saveSecretMap(tokens, for: "tokens")
        accounts.removeAll { $0.id == account.id }
        saveAccounts()
    }

    /// 建立已认证的 IMAP 客户端：有 refresh_token 时先换 access_token 再 XOAUTH2。
    /// Hotmail 官方有两个可用 IMAP 主机，主连接失败时自动回退到备用主机。
    private func makeAuthenticatedClient(for account: MailAccount) async throws -> IMAPClient {
        var accessToken = account.oauthToken
        if !account.oauthToken.isEmpty && !account.clientId.isEmpty {
            do {
                let result = try await TokenRefresher.exchange(
                    clientId: account.clientId,
                    refreshToken: account.oauthToken,
                    scopes: TokenRefresher.imapScopes
                )
                accessToken = result.accessToken
                await saveRotatedToken(result.refreshToken, for: account.email)
            } catch {
                throw AuthStageError.tokenExchange(account.email, error)
            }
        }

        let hosts = imapHosts(for: account)
        var lastError: Error = IMAPError.disconnected

        for (index, host) in hosts.enumerated() {
            // 993 被封时要尽快失败并切到 443，避免每个账号都干等
            let client = IMAPClient(host: host, port: UInt16(account.port), timeout: 8)
            do {
                do {
                    try await client.connect()
                } catch {
                    throw AuthStageError.imapConnect(host: host, port: account.port, error)
                }
                do {
                    if !account.oauthToken.isEmpty {
                        try await client.loginOAuth2(user: account.email, token: accessToken)
                    } else {
                        try await client.login(user: account.email, password: account.password)
                    }
                } catch {
                    throw AuthStageError.imapLogin(account.email, error)
                }
                return client
            } catch {
                try? await client.logout()
                lastError = error
                if index + 1 < hosts.count {
                    appendLog("↻ \(account.email) 主机 \(host) 失败，尝试 \(hosts[index + 1])")
                }
            }
        }
        throw lastError
    }

    /// Hotmail / Outlook.com 官方 IMAP 主机有两个；按主、备顺序返回，其他服务商不回退。
    private func imapHosts(for account: MailAccount) -> [String] {
        let primary = account.host
        let lowered = primary.lowercased()
        let backup: String?
        if lowered == "outlook.office365.com" {
            backup = "imap-mail.outlook.com"
        } else if lowered == "imap-mail.outlook.com" {
            backup = "outlook.office365.com"
        } else {
            backup = nil
        }
        guard let backup, backup.lowercased() != lowered else { return [primary] }
        return [primary, backup]
    }

    /// 微软 v2.0 刷新会轮换 refresh_token，必须把新值写回 Keychain，否则下次全部失效。
    @MainActor
    private func saveRotatedToken(_ token: String, for email: String) {
        guard let index = accounts.firstIndex(where: { $0.email.lowercased() == email.lowercased() }),
              accounts[index].oauthToken != token else { return }
        accounts[index].oauthToken = token
        saveAccounts()
        appendLog("↻ \(email) refresh_token 已轮换并保存")
    }

    /// 用 Web scope 换取能调 Graph / Outlook REST 的 access_token（走 443）。
    /// 返回带 scopeUsed 的结果：token 的 audience 决定该打哪个接口，不能混用。
    private func webCredential(for account: MailAccount) async throws -> TokenResult {
        if account.clientId.isEmpty {
            if !account.oauthToken.isEmpty {
                return TokenResult(accessToken: account.oauthToken,
                                   refreshToken: account.oauthToken, scopeUsed: "")
            }
            throw TokenRefreshError.noAccessToken("缺少 client_id，无法换取 Web 令牌")
        }
        let result = try await TokenRefresher.exchange(
            clientId: account.clientId,
            refreshToken: account.oauthToken,
            scopes: TokenRefresher.webScopes
        )
        await saveRotatedToken(result.refreshToken, for: account.email)
        return result
    }

    /// 取最近邮件：优先 IMAP 993（收件箱+垃圾箱），失败自动切换到 HTTPS 443。
    /// 这是解决「手机网络封 993、NWError 0 / 连接已断开」的关键兜底。
    private func fetchMails(for account: MailAccount, limit: Int = 15) async throws -> [FetchedMail] {
        let skipIMAP = await isHTTPSOnly()

        if !skipIMAP {
            var imapError: Error = IMAPError.disconnected
            do {
                let client = try await makeAuthenticatedClient(for: account)
                do {
                    let mails = try await client.fetchBodies(limit: limit)
                    try? await client.logout()
                    if !mails.isEmpty { return dedupe(mails) }
                    imapError = GraphMailError.empty
                } catch {
                    try? await client.logout()
                    imapError = error
                }
            } catch {
                imapError = error
            }
            appendLog("↻ \(account.email) IMAP 不可用（\(imapError.localizedDescription)），改用 HTTPS 443 通道")
            await MainActor.run {
                if !httpsOnly {
                    httpsOnly = true
                    appendLog("⚙ 已切换为 HTTPS 443 优先模式，后续账号不再等待 IMAP 超时")
                }
            }
            // 无论 HTTPS 是否成功，都把 IMAP 错误保留用于最终报错
            return try await fetchViaHTTPS(for: account, limit: limit, imapError: imapError)
        }

        return try await fetchViaHTTPS(for: account, limit: limit,
                                       imapError: IMAPError.disconnected)
    }

    private func fetchViaHTTPS(for account: MailAccount, limit: Int,
                               imapError: Error) async throws -> [FetchedMail] {
        do {
            let cred = try await webCredential(for: account)
            let channel = GraphMailClient.channel(for: cred.scopeUsed)
            appendLog("↻ \(account.email) 走 \(channel.label) 通道（HTTPS 443）")
            let mails = try await GraphMailClient.fetchMails(
                accessToken: cred.accessToken, scope: cred.scopeUsed, limit: limit)
            appendLog("✓ \(account.email) HTTPS 通道取到 \(mails.count) 封邮件")
            return dedupe(mails)
        } catch {
            if await isHTTPSOnly() {
                // 已经确认 IMAP 不通，HTTPS 是唯一通道，直接给出 HTTPS 的错误
                throw error
            }
            throw AuthStageError.bothChannelsFailed(imap: imapError, https: error)
        }
    }

    @MainActor
    private func isHTTPSOnly() -> Bool { httpsOnly }

    private func dedupe(_ mails: [FetchedMail]) -> [FetchedMail] {
        var seen = Set<String>()
        return mails.filter { mail in
            let key = mail.subject + "|" + mail.dateString + "|" + String(mail.body.prefix(60))
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    // MARK: - 批量检测

    /// 受控并发检测：最多 8 个同时连接，避免 3500 账号时打爆网络/内存
    func checkAllAccounts() async {
        let all = accounts
        await withTaskGroup(of: Void.self) { group in
            var iterator = all.makeIterator()
            var active = 0
            let maxConcurrent = 8

            func fill() {
                while active < maxConcurrent, let next = iterator.next() {
                    group.addTask { await self.checkAccount(next) }
                    active += 1
                }
            }
            fill()
            while await group.next() != nil {
                active -= 1
                fill()
            }
        }
    }

    private func checkAccount(_ account: MailAccount) async {
        await updateStatus(for: account.id, status: .connecting)
        do {
            // 与解析共用双通道，避免「检测失败但解析成功」的矛盾
            let mails = try await fetchMails(for: account, limit: 1)
            await updateStatus(for: account.id, status: .online)
            appendLog("✓ \(account.email) 连通（\(mails.count) 封样本）")
        } catch {
            await updateStatus(for: account.id, status: .failed)
            appendLog("✗ \(account.email) \(error.localizedDescription)")
        }
    }

    @MainActor
    private func updateStatus(for id: UUID, status: AccountStatus) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].status = status
    }

    // MARK: - 验证码提取

    /// 解析指定邮箱最近一封含验证码的邮件
    func parseCode(for account: MailAccount) async {
        await MainActor.run { parsingCodes.insert(account.id) }
        defer { Task { await MainActor.run { parsingCodes.remove(account.id) } } }

        do {
            // 优先 IMAP，993 不通时自动切 HTTPS 443（Graph / Outlook REST）
            let mails = try await fetchMails(for: account, limit: 15)
            let candidates = CodeExtractor.extract(from: mails)
            if let first = candidates.first {
                await MainActor.run { codeResults[account.id] = first }
                appendLog("✓ \(account.email) 验证码: \(first.code)（\(first.subject)）")
            } else {
                await MainActor.run {
                    codeResults[account.id] = CodeResult(
                        code: "未找到", subject: "最近 \(mails.count) 封无验证码",
                        date: "", source: ""
                    )
                }
                appendLog("✗ \(account.email) 未找到验证码（扫描 \(mails.count) 封）")
            }
        } catch {
            await MainActor.run {
                codeResults[account.id] = CodeResult(
                    code: "失败", subject: error.localizedDescription,
                    date: "", source: ""
                )
            }
            appendLog("✗ \(account.email) 解析失败: \(error.localizedDescription)")
        }
    }

    // MARK: - 同步邮件

    func syncMessages() async {
        guard !isSyncing else { return }
        await MainActor.run { isSyncing = true }
        defer { Task { await MainActor.run { isSyncing = false } } }

        var collected: [MailMessage] = []
        for account in accounts where account.status == .online {
            do {
                let client = try await makeAuthenticatedClient(for: account)
                try await client.select()
                let headers = try await client.fetchHeaders(limit: 50)
                try? await client.logout()

                for header in headers {
                    let message = MailMessage(
                        accountId: account.id,
                        accountEmail: account.email,
                        uid: header.uid,
                        from: header.from,
                        subject: header.subject,
                        date: parseDate(header.dateString),
                        snippet: "大小 \(header.size / 1024) KB"
                    )
                    collected.append(message)
                }
                appendLog("✓ \(account.email) 拉取 \(headers.count) 封")
            } catch {
                appendLog("✗ \(account.email) 同步失败: \(error.localizedDescription)")
            }
        }
        await MainActor.run {
            self.messages = collected.sorted { $0.date > $1.date }
        }
    }

    private func parseDate(_ string: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        if let date = formatter.date(from: string) { return date }
        formatter.dateFormat = "d MMM yyyy HH:mm:ss Z"
        return formatter.date(from: string) ?? Date()
    }

    // MARK: - 导出

    func exportCSV() -> String {
        var lines = ["账号,发件人,主题,时间,摘要"]
        for message in messages {
            let fields = [message.accountEmail, message.from, message.subject,
                          ISO8601DateFormatter().string(from: message.date), message.snippet]
            lines.append(fields.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 注册资料（单页）

    private func loadProfileData() {
        if let d = UserDefaults.standard.data(forKey: profilesKey),
           let v = try? JSONDecoder().decode([RegistrationProfile].self, from: d) { profiles = v }
        if let d = UserDefaults.standard.data(forKey: phoneLinksKey),
           let v = try? JSONDecoder().decode([PhoneLink].self, from: d) { phoneLinks = v }
        if let d = UserDefaults.standard.data(forKey: zipCodesKey),
           let v = try? JSONDecoder().decode([String].self, from: d) { zipCodes = v }
        // 没有自备邮编库就用 App 内置的美国邮编（510 个），随机不重复分配
        if zipCodes.isEmpty { zipCodes = Self.builtinZips }
        if let d = UserDefaults.standard.data(forKey: codeNotesKey),
           let v = try? JSONDecoder().decode([String: String].self, from: d) { codeNotes = v }
    }

    // MARK: - 取码失败原因

    static func noteKey(_ id: UUID, mail: Bool) -> String {
        id.uuidString + "|" + (mail ? "mail" : "phone")
    }

    @MainActor
    func note(for id: UUID, mail: Bool) -> String {
        codeNotes[Self.noteKey(id, mail: mail)] ?? ""
    }

    @MainActor
    private func setNote(_ id: UUID, mail: Bool, _ text: String) {
        let key = Self.noteKey(id, mail: mail)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard codeNotes[key] != nil else { return }
            codeNotes.removeValue(forKey: key)
        } else {
            guard codeNotes[key] != trimmed else { return }
            codeNotes[key] = trimmed
        }
        if let d = try? JSONEncoder().encode(codeNotes) {
            UserDefaults.standard.set(d, forKey: codeNotesKey)
        }
    }

    /// 把错误压成一句能塞进卡片的话
    private static func shortReason(_ error: Error) -> String {
        var text = error.localizedDescription
        for junk in ["The operation couldn’t be completed. ", "The operation couldn\u{2019}t be completed. ",
                     "MailHub.", "错误 ", "Error Domain="] {
            text = text.replacingOccurrences(of: junk, with: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 120 { text = String(text.prefix(120)) + "…" }
        return text
    }

    /// 内置邮编库：Bundle 里的 zips_builtin.txt
    static let builtinZips: [String] = {
        guard let url = Bundle.main.url(forResource: "zips_builtin", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return ProfileGenerator.parseZipCodes(text)
    }()

    private func saveProfiles() {
        guard let d = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(d, forKey: profilesKey)
    }

    private func saveAuxData() {
        if let d = try? JSONEncoder().encode(phoneLinks) {
            UserDefaults.standard.set(d, forKey: phoneLinksKey)
        }
        if let d = try? JSONEncoder().encode(zipCodes) {
            UserDefaults.standard.set(d, forKey: zipCodesKey)
        }
    }

    /// 邮箱密码仍从账号池（Keychain）读取，不在资料里另存一份
    func password(for email: String) -> String {
        accounts.first { $0.email.lowercased() == email.lowercased() }?.password ?? ""
    }

    /// 一次选多个文件；每个文件都按内容逐行识别，
    /// 所以邮箱、接码链接、邮编可以混在同一个 TXT 里。
    ///
    /// - Parameter replacingAccounts: true = 先清空旧邮箱账号与接码链接，
    ///   只保留本次导入的（换新一批资料时用，避免旧账号残留导致数量变多、接码错位）
    func importAuxFiles(_ urls: [URL], replacingAccounts: Bool = false) {
        if replacingAccounts {
            let dropped = accounts.count
            accounts = []
            phoneLinks = []
            saveAccounts()
            saveAuxData()
            if dropped > 0 { appendLog("已清空旧的 \(dropped) 个邮箱账号，按本次文件重新导入") }
        }
        for url in urls {
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                appendLog("✗ 读取失败: \(url.lastPathComponent)")
                continue
            }
            let ext = url.pathExtension.lowercased()
            if ext == "xlsx" || ext == "xls" {
                let result = XLSXImporter.parse(data)
                let added = addAccounts(result.accounts)
                appendLog("✓ 邮箱账号 \(url.lastPathComponent)：识别 \(result.accounts.count)，新增 \(added)")
                continue
            }
            guard let text = decodeText(data) else {
                appendLog("✗ 文本解码失败: \(url.lastPathComponent)")
                continue
            }

            var notes: [String] = []

            // 邮箱（带密码的行才收）
            let mail = AccountImporter.parse(text)
            if !mail.accounts.isEmpty {
                let added = addAccounts(mail.accounts)
                notes.append("邮箱 \(mail.accounts.count) 条（新增 \(added)）")
            }
            // 接码链接：手机号 + http 链接
            let links = ProfileGenerator.parsePhoneLinks(text)
            if !links.isEmpty {
                phoneLinks = links
                notes.append("接码 \(links.count) 条")
            }
            // 邮编库
            let zips = ProfileGenerator.parseZipCodes(text)
            if !zips.isEmpty {
                zipCodes = zips
                notes.append("邮编 \(zips.count) 个")
            }

            if notes.isEmpty {
                appendLog("✗ \(url.lastPathComponent)：没识别到邮箱 / 接码 / 邮编")
            } else {
                if !links.isEmpty || !zips.isEmpty { saveAuxData() }
                appendLog("✓ \(url.lastPathComponent)：" + notes.joined(separator: "，"))
            }
        }
        buildProfiles()
    }

    /// 配对生成资料：邮箱按序 ↔ 接码按序；邮编从（内置）邮编库里随机不重复分配。
    /// 重新生成时保留已提取的验证码、已生成的店铺名和已分配的邮编。
    func buildProfiles() {
        let previous = Dictionary(profiles.map { ($0.email.lowercased(), $0) },
                                  uniquingKeysWith: { first, _ in first })
        let pool = zipCodes.isEmpty ? Self.builtinZips : zipCodes
        let shuffledZips = pool.shuffled()
        var usedZips = Set<String>()
        var zipCursor = 0
        var built: [RegistrationProfile] = []

        for (i, account) in accounts.enumerated() {
            let link: PhoneLink? = i < phoneLinks.count ? phoneLinks[i] : nil
            let old = previous[account.email.lowercased()]

            // 已有邮编沿用，其余从库里取没被占用的，取不着再循环
            var zip = old?.zip ?? ""
            if !zip.isEmpty && usedZips.contains(zip) { zip = "" }
            if zip.isEmpty, !shuffledZips.isEmpty {
                var chosen = ""
                for step in 0..<shuffledZips.count {
                    let candidate = shuffledZips[(zipCursor + step) % shuffledZips.count]
                    if !usedZips.contains(candidate) {
                        chosen = candidate
                        zipCursor = (zipCursor + step + 1) % shuffledZips.count
                        break
                    }
                }
                if chosen.isEmpty {
                    chosen = shuffledZips[zipCursor % shuffledZips.count]
                    zipCursor = (zipCursor + 1) % shuffledZips.count
                }
                zip = chosen
            }
            if !zip.isEmpty { usedZips.insert(zip) }

            let keptStore = old?.storeName ?? ""
            // 旧版店铺名是全小写（邮箱导入时被转小写导致）：重建时补一次首字母大写
            let storeName = (keptStore.isEmpty
                || ProfileGenerator.storeNameIsFlatLowercase(keptStore, email: account.email))
                ? ProfileGenerator.makeStoreName(account.email) : keptStore
            let newPhone = link?.phone ?? ""
            // 重新导入后手机号可能换人了：号一变，旧的手机码就不属于这个号，不能留
            let keptPhoneCode = (old?.phone == newPhone) ? (old?.phoneCode ?? "") : ""
            built.append(RegistrationProfile(
                index: i + 1,
                name: ProfileGenerator.nameFromEmail(account.email),
                storeName: storeName,
                email: account.email,
                zip: zip,
                phone: newPhone,
                smsURL: link?.url ?? "",
                mailCode: old?.mailCode ?? "",
                phoneCode: keptPhoneCode
            ))
        }
        profiles = built
        saveProfiles()
        appendLog("已生成 \(built.count) 个店铺资料（邮箱 \(accounts.count) / 接码 \(phoneLinks.count)）")
        // 数量对不上就会「靠后的店铺没手机号」，而且前面可能整段错位，
        // 这里必须显式提醒，避免拿错号去接码
        if !phoneLinks.isEmpty && phoneLinks.count != accounts.count {
            appendLog("⚠️ 接码 \(phoneLinks.count) 条 ≠ 邮箱 \(accounts.count) 个：手机号会错位，"
                      + "请核对 TXT 后重新导入（选「替换」）")
        }
        // 不再自动生成「导入窗口」表格：导入 TXT 只负责生成资料，
        // 要表格请手动点「导出已取码 / 全部店铺」或菜单里的「重新导出导入表格」。
    }

    // MARK: - 代理设置 / 导出导入表

    func saveSettings() {
        UserDefaults.standard.set(proxyInfo, forKey: proxyKey)
        UserDefaults.standard.set(refreshURL, forKey: refreshURLKey)
    }

    /// 用户点「点击刷新」：先同步把界面状态改成「正在请求」，网络再慢也看得见反应
    @MainActor
    func beginIPRefresh() {
        guard !refreshingIP else { return }
        refreshingIP = true
        ipRefreshOK = nil
        ipRefreshStatus = "正在请求刷新…"
        ipRefreshLog = ""
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        appendLog("→ 点击刷新 IP")
        Task { await self.performIPRefresh() }
    }

    /// 菜单入口 / 兼容旧调用
    func refreshIP(times: Int = 1) async {
        let started = await MainActor.run { () -> Bool in
            if self.refreshingIP { return false }
            self.refreshingIP = true
            self.ipRefreshOK = nil
            self.ipRefreshStatus = "正在请求刷新…"
            self.ipRefreshLog = ""
            return true
        }
        guard started else { return }
        await performIPRefresh(attempts: max(times, 1))
    }

    /// 真正发请求：超时 10 秒、自动重试一次，结果直接写在刷新长条上
    private func performIPRefresh(attempts: Int = 2) async {
        let link = refreshURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            await finishIPRefresh(ok: false, status: "刷新链接格式不对")
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 14
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)

        var log = ""
        var status = "刷新失败"
        var ok = false

        for attempt in 1...max(attempts, 1) {
            var request = URLRequest(url: url,
                                     cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                     timeoutInterval: 10)
            request.httpMethod = "GET"
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                             + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                             forHTTPHeaderField: "User-Agent")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            do {
                let (data, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let snippet = String(data: data.prefix(60), encoding: .utf8)?
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if code == 429 {
                    status = "太频繁，等 3 秒再点"
                    ok = false
                    log += "第\(attempt)次 HTTP 429 \(snippet)\n"
                } else if (200..<400).contains(code) {
                    status = "刷新成功 HTTP \(code)"
                    ok = true
                    log += "第\(attempt)次 成功 HTTP \(code) \(snippet)\n"
                } else {
                    status = "刷新失败 HTTP \(code)"
                    ok = false
                    log += "第\(attempt)次 HTTP \(code) \(snippet)\n"
                }
            } catch {
                let ns = error as NSError
                if ns.code == NSURLErrorTimedOut {
                    status = "超时 10 秒无响应（网络不通）"
                } else if ns.code == NSURLErrorCannotFindHost {
                    status = "域名解析失败（DNS 问题）"
                } else if ns.code == NSURLErrorCannotConnectToHost {
                    status = "连不上服务器（端口被挡）"
                } else if ns.code == NSURLErrorNotConnectedToInternet {
                    status = "手机没有联网"
                } else {
                    status = "刷新失败：\(error.localizedDescription)"
                }
                ok = false
                log += "第\(attempt)次 异常 \(ns.code) \(error.localizedDescription)\n"
            }
            let snapshot = log
            await MainActor.run { self.ipRefreshLog = snapshot }
            if ok { break }
            if attempt < attempts { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }

        session.invalidateAndCancel()
        await finishIPRefresh(ok: ok, status: status)
    }

    @MainActor
    private func finishIPRefresh(ok: Bool, status: String) {
        ipRefreshStatus = status
        ipRefreshOK = ok
        refreshingIP = false
        appendLog("IP 刷新：\(status)")
    }

    /// 按「导入窗口模版」格式导出 xlsx，写到 App 的 Documents，可分享/可用文件 App 取走
    @discardableResult
    func exportImportSheet() -> URL? {
        guard !profiles.isEmpty else {
            appendLog("没有资料可导出")
            return nil
        }
        let data = XLSXExporter.make(profiles: profiles,
                                     proxy: proxyInfo.trimmingCharacters(in: .whitespacesAndNewlines),
                                     refreshURL: refreshURL.trimmingCharacters(in: .whitespacesAndNewlines),
                                     password: AppStore.registrationPassword)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmm"
        let name = "注册资料_\(formatter.string(from: Date())).xlsx"
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            // 再写一份固定名字的「最新」，在 文件 App 里一眼能找到
            try? data.write(to: dir.appendingPathComponent("注册资料.xlsx"), options: .atomic)
            pruneOldExports(in: dir, keeping: url)
            exportURL = url
            appendLog("✓ 已导出 \(name)（\(profiles.count) 行）→ 文件 App / 我的 iPhone / 注册助手")
            return url
        } catch {
            appendLog("✗ 导出失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 一次导出的结果，给界面显示用
    struct ReadyExportResult {
        var xlsx: URL?
        var txt: URL?
        /// 已写进 xlsx 的店铺数
        var exportedCount = 0
        /// 这次导的是不是「全部店铺」
        var isAll = false
        /// 没取到手机码、手机号已静默写进 TXT 的条数
        var missingPhoneCount = 0
        /// 因为还没取到邮箱码被跳过的店铺数（只有「已取码」导出才有）
        var skippedNoMailCode = 0

        var summary: String {
            var parts: [String] = []
            if exportedCount > 0 {
                parts.append(isAll ? "全部 \(exportedCount) 个店铺已导出"
                                   : "已取邮箱码 \(exportedCount) 个已导出")
            } else {
                parts.append(isAll ? "暂无可导出的店铺" : "还没有取到邮箱码的店铺")
            }
            if missingPhoneCount > 0 { parts.append("缺手机码 \(missingPhoneCount) 个号已存 TXT") }
            if skippedNoMailCode > 0 { parts.append("另有 \(skippedNoMailCode) 个还没邮箱码") }
            return parts.joined(separator: " · ")
        }
    }

    /// 一键导出：
    /// 1. 取到邮箱码的店铺（缺手机码也算）或全部店铺 → 按「比特导入窗口」模板生成 xlsx
    /// 2. 这批里没取到手机码的手机号 → **静默**写成 TXT（不弹面板、不打断当前操作）
    @discardableResult
    func exportProfiles(requireMailCode: Bool) -> ReadyExportResult {
        var result = ReadyExportResult()
        result.isAll = !requireMailCode
        guard !profiles.isEmpty else {
            exportNotice = "还没有店铺资料"
            appendLog("没有资料可导出")
            return result
        }

        // 「已取码」只认邮箱码：手机码没取到的也导出，只是手机号另存 TXT
        let chosen = requireMailCode
            ? profiles.filter { Self.isRealCode($0.mailCode) }
            : profiles
        let missingPhone = chosen.filter {
            !Self.isRealCode($0.phoneCode)
                && !$0.phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        result.exportedCount = chosen.count
        result.missingPhoneCount = missingPhone.count
        result.skippedNoMailCode = requireMailCode ? profiles.count - chosen.count : 0

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmm"
        let stamp = formatter.string(from: Date())
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let tag = requireMailCode ? "已取邮箱码" : "全部店铺"

        // 1) 选中的店铺 → 模板 xlsx
        if !chosen.isEmpty {
            let data = XLSXExporter.make(
                profiles: chosen,
                proxy: proxyInfo.trimmingCharacters(in: .whitespacesAndNewlines),
                refreshURL: refreshURL.trimmingCharacters(in: .whitespacesAndNewlines),
                password: AppStore.registrationPassword)
            let name = "比特导入窗口_\(tag)_\(stamp).xlsx"
            let url = dir.appendingPathComponent(name)
            do {
                try data.write(to: url, options: .atomic)
                // 固定名字的「最新」一份，文件 App 里一眼能找到
                try? data.write(to: dir.appendingPathComponent("比特导入窗口_\(tag).xlsx"),
                                options: .atomic)
                pruneOldExports(in: dir, keeping: url, prefix: "比特导入窗口_\(tag)_")
                exportURL = url
                result.xlsx = url
                appendLog("✓ 已导出 \(name)（\(chosen.count) 行，\(requireMailCode ? "仅已取邮箱码" : "全部店铺")）")
            } catch {
                appendLog("✗ 导出失败：\(error.localizedDescription)")
            }
        }

        // 2) 没取到手机码 → 静默 TXT（一行一个纯手机号，不加表头，方便直接批量用）
        if !missingPhone.isEmpty {
            let phones = missingPhone
                .map { $0.phone.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let text = phones.joined(separator: "\n") + "\n"
            let name = "未取码手机号_\(stamp).txt"
            let url = dir.appendingPathComponent(name)
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                try? text.write(to: dir.appendingPathComponent("未取码手机号.txt"),
                                atomically: true, encoding: .utf8)
                pruneOldExports(in: dir, keeping: url, prefix: "未取码手机号_")
                result.txt = url
                appendLog("✓ 已静默写 \(name)（\(phones.count) 个未取到手机码的号）")
            } catch {
                appendLog("✗ 未取码号码写入失败：\(error.localizedDescription)")
            }
        }

        exportNotice = result.summary
        if result.exportedCount == 0 {
            exportNotice = requireMailCode
                ? "还没有取到邮箱码的店铺：先点「取邮箱码」"
                : "还没有店铺资料"
        }
        return result
    }

    /// 只留最近 5 份带时间戳的导出，避免 Documents 里堆一堆
    private func pruneOldExports(in dir: URL, keeping newest: URL, prefix: String = "注册资料_") {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir,
                                                      includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: .skipsHiddenFiles) else { return }
        let exports = items
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .compactMap { u -> (URL, Date)? in
                guard let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                else { return nil }
                return (u, d)
            }
            .sorted { $0.1 > $1.1 }
        for (u, _) in exports.dropFirst(5) where u != newest {
            try? fm.removeItem(at: u)
        }
    }

    /// 真正把一批资料清干净：店铺资料、邮箱账号、接码链接一起清。
    /// 只清 profiles 的话，账号池里残留的旧号会在下次导入时又变回「店铺」，
    /// 数量变多、手机号还会错位，所以这里必须连账号一起清。
    func clearProfiles() {
        let mailCount = accounts.count
        let storeCount = profiles.count
        profiles = []
        accounts = []
        phoneLinks = []
        zipCodes = Self.builtinZips
        exportURL = nil
        exportNotice = ""
        saveProfiles()
        saveAccounts()
        saveAuxData()
        appendLog("已清空：\(storeCount) 个店铺资料、\(mailCount) 个邮箱账号（含接码链接）")
    }

    // MARK: 双验证码提取

    /// 取邮箱验证码。
    /// 通道顺序改成「HTTPS（Graph / Outlook REST）→ IMAP」：
    /// HTTPS 返回的正文是微软服务端解码好的 HTML，不会踩 multipart / base64 的坑；
    /// IMAP 留作兜底（没网走 443、或账号缺 client_id 时）。
    private func mailCode(for email: String) async throws -> String {
        guard let account = accounts.first(where: {
            $0.email.lowercased() == email.lowercased()
        }) else {
            throw ProfileError.accountNotFound(email)
        }
        // 微软系邮箱早就不认密码登录了，缺令牌时先给一句人话，不白跑一轮超时
        let microsoftHosts = ["outlook", "hotmail", "live.", "office365", "msn"]
        let isMS = microsoftHosts.contains { account.host.lowercased().contains($0) }
        if account.oauthToken.isEmpty && isMS {
            throw ProfileError.missingToken(account.email)
        }

        var notes: [String] = []

        // ① HTTPS 通道
        do {
            let cred = try await webCredential(for: account)
            let channel = GraphMailClient.channel(for: cred.scopeUsed)
            let mails = try await GraphMailClient.fetchMails(
                accessToken: cred.accessToken, scope: cred.scopeUsed, limit: 20)
            if let hit = CodeExtractor.extract(from: mails).first {
                appendLog("✓ \(email) \(channel.label) 取到 \(mails.count) 封 → 码 \(hit.code)")
                return hit.code
            }
            notes.append("\(channel.label) \(mails.count) 封")
            logMailDiagnostics(email: email, mails: mails, channel: channel.label)
        } catch {
            notes.append("HTTPS 失败")
            appendLog("✗ \(email) HTTPS: \(error.localizedDescription)")
        }

        // ② IMAP 兜底
        do {
            let client = try await makeAuthenticatedClient(for: account)
            let mails = try await client.fetchBodies(limit: 20)
            try? await client.logout()
            if let hit = CodeExtractor.extract(from: mails).first {
                appendLog("✓ \(email) IMAP 取到 \(mails.count) 封 → 码 \(hit.code)")
                return hit.code
            }
            notes.append("IMAP \(mails.count) 封")
            logMailDiagnostics(email: email, mails: mails, channel: "IMAP")
        } catch {
            notes.append("IMAP 失败")
            appendLog("✗ \(email) IMAP: \(error.localizedDescription)")
        }

        throw ProfileError.noCodeDetail(notes.joined(separator: "，"))
    }

    /// 取不到码时把「取了几封 / 每封主题 / 正文长度 / 正文样本」写进运行日志，
    /// 下次直接把日志截图发来就能定位是没取到信，还是正文解码不对。
    private func logMailDiagnostics(email: String, mails: [FetchedMail], channel: String) {
        let emptyBodies = mails.filter {
            $0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
        appendLog("ℹ \(email) \(channel)：\(mails.count) 封，正文为空 \(emptyBodies) 封")
        for mail in mails.prefix(5) {
            appendLog("ℹ · \(mail.subject)（\(mail.body.count) 字）")
        }
        if let sample = mails.first(where: { !$0.body.isEmpty })?.body {
            let flat = sample
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "  ", with: " ")
            appendLog("ℹ 正文样本：\(flat.prefix(160))")
        }
    }

    @MainActor
    private func profileSnapshot(_ id: UUID) -> RegistrationProfile? {
        profiles.first { $0.id == id }
    }

    @MainActor
    private func allProfileIDs() -> [UUID] { profiles.map { $0.id } }

    @MainActor
    private func markBusy(_ id: UUID, mail: Bool, _ busy: Bool) {
        if mail {
            if busy { busyMailCodes.insert(id) } else { busyMailCodes.remove(id) }
        } else {
            if busy { busyPhoneCodes.insert(id) } else { busyPhoneCodes.remove(id) }
        }
    }

    @MainActor
    private func updateCode(_ id: UUID, mail: String?, phone: String?) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        if let m = mail { profiles[index].mailCode = m }
        if let p = phone { profiles[index].phoneCode = p }
        saveProfiles()
    }

    func fetchMailCode(for id: UUID) async {
        guard let profile = await profileSnapshot(id) else { return }
        await markBusy(id, mail: true, true)
        defer { Task { await self.markBusy(id, mail: true, false) } }
        do {
            let code = try await mailCode(for: profile.email)
            await updateCode(id, mail: code, phone: nil)
            await setNote(id, mail: true, "")
            appendLog("✓ \(profile.email) 邮箱码 \(code)")
        } catch {
            var isNoCode = false
            if let e = error as? ProfileError {
                switch e {
                case .noCode, .noCodeDetail: isNoCode = true
                default: break
                }
            }
            await updateCode(id, mail: isNoCode ? "未收到" : "失败", phone: nil)
            await setNote(id, mail: true, Self.shortReason(error))
            appendLog("✗ \(profile.email) 邮箱码: \(error.localizedDescription)")
        }
    }

    func fetchPhoneCode(for id: UUID) async {
        guard let profile = await profileSnapshot(id) else { return }
        guard !profile.smsURL.isEmpty else {
            await updateCode(id, mail: nil, phone: "无链接")
            await setNote(id, mail: false, ProfileError.noSMSLink.localizedDescription)
            appendLog("✗ \(profile.email) \(ProfileError.noSMSLink.localizedDescription)")
            return
        }
        await markBusy(id, mail: false, true)
        defer { Task { await self.markBusy(id, mail: false, false) } }
        await setNote(id, mail: false, "正在取码…")

        // 短信常常晚到几十秒：边等边重看，出码立刻返回；限流则明确提示等多久
        let fetch = await SMSClient.poll(urlString: profile.smsURL) { message in
            Task { await self.setNote(id, mail: false, message) }
        }

        switch fetch.phase {
        case .code(let code):
            await updateCode(id, mail: nil, phone: code)
            await setNote(id, mail: false, "")
            appendLog("✓ \(profile.phone) 手机码 \(code)（\(fetch.tries) 次 / \(Int(fetch.waited))s）")
        case .noSMS:
            await updateCode(id, mail: nil, phone: "暂无短信")
            await setNote(id, mail: false, "短信还没到（已等 \(Int(fetch.waited)) 秒）· 收到后再点一次")
            appendLog("… \(profile.phone) 等 \(Int(fetch.waited))s 无短信：\(Self.brief(fetch.raw))")
        case .limited:
            await updateCode(id, mail: nil, phone: "失败")
            await setNote(id, mail: false, "接码平台限流：等 20~30 秒再点")
            appendLog("✗ \(profile.phone) 接码平台限流：\(Self.brief(fetch.raw))")
        case .unparsed(let text):
            await updateCode(id, mail: nil, phone: "未提取")
            await setNote(id, mail: false, "取到内容但没识别出验证码（原文已写运行日志）")
            appendLog("✗ \(profile.phone) 解析失败：\(Self.brief(text))")
        }
    }

    /// 日志里只留一行可读原文，方便判断是「还没收到」还是「格式变了」
    static func brief(_ text: String, limit: Int = 140) -> String {
        let t = SMSClient.plainText(text)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "(空)" }
        return t.count > limit ? String(t.prefix(limit)) + "…" : t
    }

    /// 批量并发限制 4，避免触发微软令牌端点 / 接码平台限流
    func fetchAllMailCodes() async {
        let ids = await allProfileIDs()
        await withTaskGroup(of: Void.self) { group in
            var iterator = ids.makeIterator()
            var active = 0
            func fill() {
                while active < 4, let id = iterator.next() {
                    group.addTask { await self.fetchMailCode(for: id) }
                    active += 1
                }
            }
            fill()
            while await group.next() != nil { active -= 1; fill() }
        }
    }

    func fetchAllPhoneCodes() async {
        let ids = await allProfileIDs()
        await withTaskGroup(of: Void.self) { group in
            var iterator = ids.makeIterator()
            var active = 0
            func fill() {
                while active < 4, let id = iterator.next() {
                    group.addTask { await self.fetchPhoneCode(for: id) }
                    active += 1
                }
            }
            fill()
            while await group.next() != nil { active -= 1; fill() }
        }
    }

    // MARK: 翻页自动收码：补齐缺失的码，双码齐全后自动停止

    /// 真实验证码（"失败 / 未收到 / 暂无短信 / 无链接 / 未提取" 都不算出码）
    static func isRealCode(_ code: String) -> Bool {
        !code.isEmpty && !["失败", "未收到", "暂无短信", "无链接", "未提取"].contains(code)
    }

    /// 这一页的邮箱码与手机码是否都拿到了
    @MainActor
    func bothCodesReady(for id: UUID) -> Bool {
        guard let p = profiles.first(where: { $0.id == id }) else { return false }
        return Self.isRealCode(p.mailCode) && Self.isRealCode(p.phoneCode)
    }

    /// 只收取尚未出码的通道；已出码的不再重复请求，避免触发限流
    @MainActor
    func fetchMissingCodes(for id: UUID) async {
        guard let p = profiles.first(where: { $0.id == id }) else { return }
        let needMail = !Self.isRealCode(p.mailCode)
        let needPhone = !Self.isRealCode(p.phoneCode)
        guard needMail || needPhone else { return }
        await withTaskGroup(of: Void.self) { group in
            if needMail { group.addTask { await self.fetchMailCode(for: id) } }
            if needPhone { group.addTask { await self.fetchPhoneCode(for: id) } }
        }
    }

    /// 手动「立即重收」：清掉本页两个码，让轮询从头重新收取
    /// 注意：由 SwiftUI 按钮同步调用，不能标 @MainActor（与 buildProfiles 同理）
    func resetCodes(for id: UUID) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].mailCode = ""
        profiles[i].phoneCode = ""
        saveProfiles()
    }

    // MARK: - 日志

    func log(_ line: String) {
        appendLog(line)
    }

    // MARK: - 文件导入（TXT / XLSX，支持安全作用域 URL）

    /// 处理从文件 App 分享进来或从文件选择器选中的文件
    func importFile(from url: URL) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            log("文件读取失败: \(url.lastPathComponent)")
            return
        }

        let ext = url.pathExtension.lowercased()
        let result: ImportResult
        if ext == "xlsx" {
            result = XLSXImporter.parse(data)
            log("解析 xlsx: \(url.lastPathComponent)")
        } else {
            guard let text = decodeText(data) else {
                log("文本解码失败（仅支持 UTF-8 / GBK 的 TXT 或 xlsx）")
                return
            }
            result = AccountImporter.parse(text)
            log("解析 TXT: \(url.lastPathComponent)")
        }

        if result.accounts.isEmpty {
            log("未识别到账号: \(result.totalLines) 行，跳过 \(result.skipped) 行")
        }
        pendingImport = result
    }

    /// 优先 UTF-8，回退 GB18030/GBK
    private func decodeText(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        for encoding in [String.Encoding(rawValue: 0x80000632),
                         String.Encoding(rawValue: 0x80000421)] {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return nil
    }

    /// 确认导入预览里的账号
    func commitPendingImport() -> Int {
        guard let result = pendingImport else { return 0 }
        let added = addAccounts(result.accounts)
        pendingImport = nil
        return added
    }

    private func appendLog(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        Task { @MainActor in
            self.logText += "[\(stamp)] \(line)\n"
        }
    }

    // MARK: - 凭据存储（密码与令牌分离）
    //
    // TrollStore 装的是未签名包，没有 keychain-access-groups 权限，
    // SecItemAdd 会静默返回 -34018（errSecMissingEntitlement）。
    // 之前只写 Keychain，结果重启 App 后邮箱密码和 refresh_token 全部丢失，
    // 表现就是「点取邮箱码一直失败」。
    // 现在：UserDefaults（文件）为主，Keychain 作为额外备份，读取时文件优先。

    private func secretFileKey(_ key: String) -> String { "mailhub.secret." + key }

    private func saveSecretMap(_ map: [String: String], for key: String) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        // 1) 落盘（可靠）
        UserDefaults.standard.set(data, forKey: secretFileKey(key))
        // 2) Keychain 尽量也存一份（有权限时更安全，失败不影响功能）
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        let attributes: [String: Any] = query.merging([
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]) { _, new in new }
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private func readSecretMap(for key: String) -> [String: String] {
        // 文件优先
        if let data = UserDefaults.standard.data(forKey: secretFileKey(key)),
           let map = try? JSONDecoder().decode([String: String].self, from: data),
           !map.isEmpty {
            return map
        }
        // 兼容旧版只存在 Keychain 的数据
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let map = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        // 读到旧数据就顺手迁到文件，下次不用再问 Keychain
        UserDefaults.standard.set(data, forKey: secretFileKey(key))
        return map
    }
}
