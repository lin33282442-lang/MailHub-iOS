import Foundation

enum MailProtocol: String, Codable, CaseIterable, Identifiable {
    case imap = "IMAP"
    case pop3 = "POP3"
    var id: String { rawValue }
}

enum AccountStatus: String, Codable {
    case idle = "未检测"
    case connecting = "连接中"
    case online = "已连接"
    case failed = "认证失败"
}

struct MailAccount: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var email: String = ""
    var password: String = ""
    /// refresh_token（长期令牌，存 Keychain；用它在认证前换取 access_token）
    var oauthToken: String = ""
    /// OAuth2 client_id（四段格式的第三段 UUID；与 refresh_token 配套使用）
    var clientId: String = ""
    var protocolType: MailProtocol = .imap
    var host: String = ""
    var port: Int = 993
    var smtpHost: String = ""
    var smtpPort: Int = 587
    var ssl: Bool = true
    var remark: String = ""
    var status: AccountStatus = .idle
}

struct MailMessage: Identifiable, Hashable {
    var id: UUID = UUID()
    var accountId: UUID
    var accountEmail: String
    var uid: UInt32
    var from: String = ""
    var subject: String = ""
    var date: Date = Date()
    var snippet: String = ""
}
