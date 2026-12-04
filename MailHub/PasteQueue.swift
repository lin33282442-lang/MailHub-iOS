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

    /// 排队的先后按目标站点注册/开店表单的实际填写顺序：
    /// 邮箱 → 密码 → 姓名 → 店铺名 → 邮编 → 电话，
    /// 后面接两个验证码和接码链接（有内容才排进去）。
    static func items(for profile: RegistrationProfile) -> [PasteItem] {
        var list: [PasteItem] = []

        func add(_ label: String, _ value: String, mono: Bool = false) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { return }
            list.append(PasteItem(id: "\(list.count)-\(label)",
                                  label: label, value: v, mono: mono))
        }

        add("邮箱", profile.email, mono: true)
        add("密码", AppStore.registrationPassword, mono: true)
        add("姓名", ProfileGenerator.nameParts(profile.name).joined(separator: " "))
        add("店铺名", profile.storeName)
        add("邮编", profile.zip)
        add("电话", profile.phone, mono: true)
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
