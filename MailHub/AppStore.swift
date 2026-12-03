import Foundation
import SwiftUI
import Security

final class AppStore: ObservableObject {
    @Published var accounts: [MailAccount] = []
    @Published var messages: [MailMessage] = []
    @Published var isSyncing = false
    @Published var logText = ""

    private let accountsKey = "mailhub.accounts.v1"
    private let service = "com.mailhub.credentials"

    init() {
        loadAccounts()
    }

    // MARK: - 账号持久化

    private func loadAccounts() {
        guard let data = UserDefaults.standard.data(forKey: accountsKey),
              let decoded = try? JSONDecoder().decode([MailAccount].self, from: data) else { return }
        accounts = decoded
        for account in accounts {
            if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                if let password = readSecret(for: account.email) {
                    accounts[index].password = password
                }
                if let token = readSecret(for: account.email + "#oauth") {
                    accounts[index].oauthToken = token
                }
            }
        }
    }

    private func saveAccounts() {
        var toStore = accounts
        for index in toStore.indices {
            let email = toStore[index].email
            if !toStore[index].password.isEmpty {
                saveSecret(toStore[index].password, for: email)
            }
            if !toStore[index].oauthToken.isEmpty {
                saveSecret(toStore[index].oauthToken, for: email + "#oauth")
            }
            toStore[index].password = ""
            toStore[index].oauthToken = ""
        }
        guard let data = try? JSONEncoder().encode(toStore) else { return }
        UserDefaults.standard.set(data, forKey: accountsKey)
    }

    func addAccount(_ account: MailAccount) {
        accounts.append(account)
        saveAccounts()
    }

    /// 批量导入：自动跳过与现有账号重复的邮箱，返回实际导入数量
    func addAccounts(_ newAccounts: [MailAccount]) -> Int {
        var existing = Set(accounts.map { $0.email.lowercased() })
        var added = 0
        for account in newAccounts {
            let key = account.email.lowercased()
            guard !key.isEmpty, !existing.contains(key) else { continue }
            existing.insert(key)
            accounts.append(account)
            added += 1
        }
        if added > 0 { saveAccounts() }
        appendLog("TXT 导入完成：新增 \(added) 个，跳过重复 \(newAccounts.count - added) 个")
        return added
    }

    func updateAccount(_ account: MailAccount) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        saveAccounts()
    }

    func deleteAccount(_ account: MailAccount) {
        deleteSecret(for: account.email)
        deleteSecret(for: account.email + "#oauth")
        accounts.removeAll { $0.id == account.id }
        saveAccounts()
    }

    // MARK: - 批量检测

    func checkAllAccounts() async {
        await withTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask {
                    await self.checkAccount(account)
                }
            }
        }
    }

    private func checkAccount(_ account: MailAccount) async {
        await updateStatus(for: account.id, status: .connecting)
        do {
            let client = IMAPClient(host: account.host, port: UInt16(account.port))
            try await client.connect()
            if !account.oauthToken.isEmpty {
                try await client.loginOAuth2(user: account.email, token: account.oauthToken)
            } else {
                try await client.login(user: account.email, password: account.password)
            }
            try? await client.logout()
            await updateStatus(for: account.id, status: .online)
            appendLog("✓ \(account.email) 连接成功\(account.oauthToken.isEmpty ? "" : " (OAuth2)")")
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

    // MARK: - 同步邮件

    func syncMessages() async {
        guard !isSyncing else { return }
        await MainActor.run { isSyncing = true }
        defer { Task { await MainActor.run { isSyncing = false } } }

        var collected: [MailMessage] = []
        for account in accounts where account.status == .online {
            do {
                let client = IMAPClient(host: account.host, port: UInt16(account.port))
                try await client.connect()
                if !account.oauthToken.isEmpty {
                    try await client.loginOAuth2(user: account.email, token: account.oauthToken)
                } else {
                    try await client.login(user: account.email, password: account.password)
                }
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

    // MARK: - 日志

    func log(_ line: String) {
        appendLog(line)
    }

    private func appendLog(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        Task { @MainActor in
            self.logText += "[\(stamp)] \(line)\n"
        }
    }

    // MARK: - Keychain（密码与 OAuth 令牌均加密存储）

    private func saveSecret(_ value: String, for key: String) {
        guard let data = value.data(using: .utf8) else { return }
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

    private func readSecret(for key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func deleteSecret(for key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
