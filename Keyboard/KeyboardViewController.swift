import UIKit

/// 与主 App 共享的队列结构（必须与 MailHub/PasteShared.swift 保持一致）
struct SharedPasteItem: Codable {
    let label: String
    let value: String
}

struct SharedPasteQueue: Codable {
    var title: String
    var items: [SharedPasteItem]
    var index: Int
}

/// 自定义键盘：在任何 App 的输入框里，直接点按钮把当前字段插进去。
///
/// 这是 iOS 上唯一能做到「不切换 App 就能填下一个字段」的机制——
/// 键盘本身运行在输入框所在的 App 之上，`insertText` 写进去的就是真实文本。
/// 不注入、不模拟点击、不读屏幕内容。
@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {

    private let groupID = "group.com.zhuce.zc"
    private let queueKey = "paste.queue.v1"

    private var queue = SharedPasteQueue(title: "", items: [], index: 0)
    private var timer: Timer?

    private let titleLabel = UILabel()
    private let progressLabel = UILabel()
    private let fieldLabel = UILabel()
    private let valueLabel = UIButton(type: .system)
    private let mainButton = UIButton(type: .system)
    private let prevButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let globeButton = UIButton(type: .system)

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        reload()
        // 键盘进程在可见期间一直存活，用低频轮询跟主 App 同步即可
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.reloadIfChanged()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    // MARK: - 界面

    private func setupUI() {
        view.backgroundColor = UIColor.systemGroupedBackground

        titleLabel.text = "注册助手"
        titleLabel.font = .systemFont(ofSize: 11, weight: .heavy)
        titleLabel.textColor = .secondaryLabel

        progressLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        progressLabel.textColor = .secondaryLabel
        progressLabel.textAlignment = .right

        fieldLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        fieldLabel.textColor = .secondaryLabel

        valueLabel.titleLabel?.font = .monospacedSystemFont(ofSize: 16, weight: .bold)
        valueLabel.titleLabel?.lineBreakMode = .byTruncatingMiddle
        valueLabel.setTitleColor(.label, for: .normal)
        valueLabel.contentHorizontalAlignment = .left
        valueLabel.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        valueLabel.backgroundColor = .secondarySystemBackground
        valueLabel.layer.cornerRadius = 8
        valueLabel.addTarget(self, action: #selector(handleInsert), for: .touchUpInside)

        mainButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        mainButton.setTitleColor(.white, for: .normal)
        mainButton.backgroundColor = .systemBlue
        mainButton.layer.cornerRadius = 8
        mainButton.addTarget(self, action: #selector(handleInsert), for: .touchUpInside)

        style(prevButton, title: "‹ 上一项", tint: .label)
        prevButton.addTarget(self, action: #selector(handlePrev), for: .touchUpInside)

        style(reloadButton, title: "重载", tint: .label)
        reloadButton.addTarget(self, action: #selector(reload), for: .touchUpInside)

        style(globeButton, title: "🌐", tint: .label)
        globeButton.addTarget(self, action: #selector(handleGlobe), for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [titleLabel, progressLabel])
        header.axis = .horizontal
        header.distribution = .equalSpacing

        let bottom = UIStackView(arrangedSubviews: [prevButton, reloadButton, globeButton])
        bottom.axis = .horizontal
        bottom.distribution = .fillEqually
        bottom.spacing = 6

        let root = UIStackView(arrangedSubviews: [header, fieldLabel, valueLabel, mainButton, bottom])
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        let height = view.heightAnchor.constraint(equalToConstant: 214)
        height.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            height,
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            root.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -8),
            header.heightAnchor.constraint(equalToConstant: 14),
            fieldLabel.heightAnchor.constraint(equalToConstant: 14),
            valueLabel.heightAnchor.constraint(equalToConstant: 46),
            mainButton.heightAnchor.constraint(equalToConstant: 42),
            bottom.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    private func style(_ button: UIButton, title: String, tint: UIColor) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(tint, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        button.backgroundColor = .secondarySystemBackground
        button.layer.cornerRadius = 7
    }

    // MARK: - 数据

    @objc private func reload() {
        let defaults = UserDefaults(suiteName: groupID)
        if let data = defaults?.data(forKey: queueKey),
           let decoded = try? JSONDecoder().decode(SharedPasteQueue.self, from: data) {
            queue = decoded
        } else {
            queue = SharedPasteQueue(title: "", items: [], index: 0)
        }
        render()
    }

    private func reloadIfChanged() {
        let defaults = UserDefaults(suiteName: groupID)
        guard let data = defaults?.data(forKey: queueKey),
              let decoded = try? JSONDecoder().decode(SharedPasteQueue.self, from: data) else { return }
        if decoded.items.count != queue.items.count
            || decoded.index != queue.index
            || decoded.title != queue.title {
            queue = decoded
            render()
        }
    }

    private func persist() {
        guard let defaults = UserDefaults(suiteName: groupID),
              let data = try? JSONEncoder().encode(queue) else { return }
        defaults.set(data, forKey: queueKey)
    }

    private var current: SharedPasteItem? {
        queue.items.indices.contains(queue.index) ? queue.items[queue.index] : nil
    }

    // MARK: - 渲染

    private func render() {
        let total = queue.items.count
        if total == 0 {
            titleLabel.text = "注册助手"
            progressLabel.text = ""
            fieldLabel.text = "还没有队列"
            valueLabel.setTitle("先在 App 里点「连续粘贴」", for: .normal)
            mainButton.setTitle("点此重新载入", for: .normal)
            mainButton.backgroundColor = .systemGray
            mainButton.isEnabled = true
            prevButton.isEnabled = false
            return
        }

        titleLabel.text = queue.title.isEmpty ? "注册助手" : queue.title
        let shown = min(queue.index + 1, total)
        progressLabel.text = "\(shown) / \(total)"

        if let item = current {
            fieldLabel.text = "下一个要填：\(item.label)"
            valueLabel.setTitle(item.value, for: .normal)
            if queue.index + 1 < total {
                mainButton.setTitle("插入并下一项（\(queue.items[queue.index + 1].label)）", for: .normal)
                mainButton.backgroundColor = .systemBlue
            } else {
                mainButton.setTitle("插入这一项（最后一项）", for: .normal)
                mainButton.backgroundColor = .systemBlue
            }
            mainButton.isEnabled = true
            prevButton.isEnabled = queue.index > 0
        } else {
            // index 已越过末尾 = 这一份全部填完
            fieldLabel.text = "这一份已经全部插入"
            valueLabel.setTitle("点左上角退出键盘，或打开下一份资料", for: .normal)
            mainButton.setTitle("重新开始这一份", for: .normal)
            mainButton.backgroundColor = .systemGreen
            mainButton.isEnabled = true
            prevButton.isEnabled = total > 0
        }
    }

    // MARK: - 动作

    @objc private func handleInsert() {
        guard let item = current else {
            if queue.items.isEmpty {
                reload()
            } else {
                queue.index = 0
                persist()
                render()
            }
            return
        }
        textDocumentProxy.insertText(item.value)
        queue.index += 1
        persist()
        render()
    }

    @objc private func handlePrev() {
        guard queue.index > 0 else { return }
        queue.index -= 1
        persist()
        render()
        if let item = current {
            textDocumentProxy.insertText(item.value)
            queue.index += 1
            persist()
            render()
        }
    }

    @objc private func handleGlobe() {
        advanceToNextInputMode()
    }
}
