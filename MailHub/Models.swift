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
    /// OAuth2 访问令牌（Hotmail/Outlook/Gmail 必须用它认证，存 Keychain）
    var oauthToken: String = ""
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
