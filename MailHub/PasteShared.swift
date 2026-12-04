import Foundation

/// 主 App 与键盘扩展之间的桥：把当前队列写进 App Group，
/// 键盘在任意输入框里就能直接「插入下一项」。
enum PasteSharedStore {

    static let groupID = "group.com.zhuce.zc"
    static let queueKey = "paste.queue.v1"

    struct Item: Codable {
        let label: String
        let value: String
    }

    struct Queue: Codable {
        var title: String
        var items: [Item]
        var index: Int
    }

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: groupID)
    }

    /// App Group 能不能真的拿到容器。未签名安装时理论上有效，
    /// 但万一系统没给，这里会返回 false，界面上要提示改用剪贴板模式。
    static var available: Bool {
        defaults != nil
    }

    static func publish(items: [PasteItem], index: Int, title: String) {
        guard let defaults = defaults else { return }
        let queue = Queue(title: title,
                          items: items.map { Item(label: $0.label, value: $0.value) },
                          index: index)
        guard let data = try? JSONEncoder().encode(queue) else { return }
        defaults.set(data, forKey: queueKey)
    }

    static func clear() {
        defaults?.removeObject(forKey: queueKey)
    }

    /// 键盘那边现在停在第几项（用于界面上显示「键盘已同步」）
    static func currentIndex() -> Int? {
        guard let defaults = defaults,
              let data = defaults.data(forKey: queueKey),
              let queue = try? JSONDecoder().decode(Queue.self, from: data) else { return nil }
        return queue.index
    }
}
