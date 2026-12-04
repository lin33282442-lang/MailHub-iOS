import Foundation

/// 连续粘贴队列里的一项
struct PasteItem: Identifiable, Hashable {
    let id: String
    /// 显示的名字，例如「邮箱」
    let label: String
    /// 真正写进剪贴板的内容
    let value: String
    /// 邮箱、密码、电话这类用等宽字体显示，方便核对
    let mono: Bool
}

/// 把一份资料拆成「按表单顺序」的粘贴队列。
///
/// 只做一件事：把已经生成好的资料排好队，一次复制一项。
/// 不碰任何第三方 App，不改它的运行环境，也不模拟点击——
/// 完全靠系统剪贴板，用户在目标页面长按粘贴即可。
enum PasteQueue {

    /// 排队的先后严格按 Vinted「Sign up」页的实际字段顺序：
    /// First name → Last name → Email → Password → Postal code，
    /// 后面才是电话、两个验证码、接码链接、店铺名（开店时才用到）。
    /// 姓名会被拆成两段，因为页面上就是两个独立输入框。
    static func items(for profile: RegistrationProfile) -> [PasteItem] {
        var list: [PasteItem] = []

        func add(_ label: String, _ value: String, mono: Bool = false) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { return }
            list.append(PasteItem(id: "\(list.count)-\(label)",
                                  label: label, value: v, mono: mono))
        }

        let parts = ProfileGenerator.nameParts(profile.name)
        if let first = parts.first {
            if parts.count > 1 {
                add("名 First name", first)
                add("姓 Last name", parts.dropFirst().joined(separator: " "))
            } else {
                add("姓名", first)
            }
        }
        add("邮箱 Email", profile.email, mono: true)
        add("密码 Password", AppStore.registrationPassword, mono: true)
        add("邮编 Postal", profile.zip, mono: true)
        add("电话 Phone", profile.phone, mono: true)
        if AppStore.isRealCode(profile.mailCode) {
            add("邮箱验证码", profile.mailCode, mono: true)
        }
        if AppStore.isRealCode(profile.phoneCode) {
            add("手机验证码", profile.phoneCode, mono: true)
        }
        add("接码链接", profile.smsURL, mono: true)
        return list
    }
}
