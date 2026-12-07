import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    var body: some View {
        // 单页「注册资料」：姓名 / 店铺名 / 邮箱 / 邮编 / 电话 / 双验证码，全部点击即复制
        RegistrationView()
    }
}

// MARK: - 账号管理

struct AccountsView: View {
    @EnvironmentObject var store: AppStore
    @State private var showingAdd = false
    @State private var showingImporter = false

    var body: some View {
        AppNav {
            List {
                Section {
                    Button {
                        Task { await store.checkAllAccounts() }
                    } label: {
                        Label("批量检测全部账号", systemImage: "bolt.fill")
                    }
                    Button { showingAdd = true } label: {
                        Label("添加邮箱账号", systemImage: "plus.circle.fill")
                    }
                    Button { showingImporter = true } label: {
                        Label("从 TXT / XLSX 导入账号", systemImage: "doc.text.fill")
                    }
                    Button {
                        Task {
                            await withTaskGroup(of: Void.self) { group in
                                var iterator = store.accounts.makeIterator()
                                var active = 0
                                func fill() {
                                    while active < 5, let next = iterator.next() {
                                        group.addTask { await store.parseCode(for: next) }
                                        active += 1
                                    }
                                }
                                fill()
                                while await group.next() != nil { active -= 1; fill() }
                            }
                        }
                    } label: {
                        Label("批量解析全部验证码", systemImage: "wand.and.rays")
                    }
                    .disabled(store.accounts.isEmpty)
                }
                Section("账号列表") {
                    ForEach(store.accounts) { account in
                        AccountRow(account: account)
                    }
                    .onDelete { indexSet in
                        for index in indexSet { store.deleteAccount(store.accounts[index]) }
                    }
                }
            }
            .navigationTitle("验证码提取")
            .sheet(isPresented: $showingAdd) {
                AddAccountView().environmentObject(store)
            }
            .sheet(item: $store.pendingImport) { result in
                ImportPreviewView(result: result).environmentObject(store)
            }
            .sheet(isPresented: $showingImporter) {
                DocumentPicker(
                    onPick: { url in
                        // 延迟弹出预览页，等选择器完全关闭，避免 iOS 16 上两个 presentation 冲突导致"无反应"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            store.importFile(from: url)
                        }
                    },
                    onDone: { showingImporter = false }
                )
            }
            .overlay {
                if store.accounts.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "envelope.badge")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("还没有邮箱").font(.headline)
                        Text("点上方「从 TXT / XLSX 导入账号」批量添加，再点邮箱的「解析」提取验证码")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
            }
        }
    }
}

struct ImportPreviewView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let result: ImportResult
    @State private var importedEmails: Set<String> = []
    @State private var showAll = false

    /// 尚未导入的账号
    private var pending: [MailAccount] {
        result.accounts.filter { !importedEmails.contains($0.email) }
    }
    private var shown: [MailAccount] {
        showAll ? pending : Array(pending.prefix(30))
    }

    var body: some View {
        AppNav {
            List {
                Section("识别结果") {
                    HStack { Text("识别到账号"); Spacer(); Text("\(result.accounts.count) 个").foregroundStyle(.green) }
                    HStack { Text("已导入"); Spacer(); Text("\(importedEmails.count) 个").foregroundStyle(.blue) }
                    HStack { Text("待导入"); Spacer(); Text("\(pending.count) 个").foregroundStyle(.orange) }
                    HStack { Text("跳过无效行"); Spacer(); Text("\(result.skipped) 行").foregroundStyle(.secondary) }
                }

                Section(pending.isEmpty ? "全部导入完成" : (showAll ? "账号列表（点 ＋ 逐个添加）" : "账号列表（前 30 条）")) {
                    ForEach(shown) { account in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(account.email)
                                        .font(.system(size: 14, weight: .medium))
                                    if !account.oauthToken.isEmpty {
                                        Text("OAuth2").font(.caption2)
                                            .padding(.horizontal, 5)
                                            .background(Color.green.opacity(0.15))
                                            .cornerRadius(4)
                                    }
                                }
                                Text("\(account.protocolType.rawValue) · \(account.host):\(account.port)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                importOne(account)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 3)
                    }
                    if pending.count > 30 && !showAll {
                        Button("显示全部 \(pending.count) 条（列表较长会略卡）") { showAll = true }
                    }
                }

                Section {
                    Button("导入全部剩余 \(pending.count) 个") {
                        let added = store.addAccounts(pending)
                        importedEmails.formUnion(pending.map { $0.email })
                        if added == 0 { store.log("账号均已存在，未新增") }
                    }
                    .disabled(pending.isEmpty)
                    Button("完成") {
                        store.pendingImport = nil
                        dismiss()
                    }
                }
            }
            .navigationTitle("逐个导入账号")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func importOne(_ account: MailAccount) {
        let added = store.addAccounts([account])
        importedEmails.insert(account.email)
        if added == 0 {
            store.log("\(account.email) 已存在，跳过")
        }
    }
}

struct AccountRow: View {
    @EnvironmentObject var store: AppStore
    let account: MailAccount

    private var result: CodeResult? { store.codeResults[account.id] }
    private var isParsing: Bool { store.parsingCodes.contains(account.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(account.email)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                statusBadge
            }
            HStack {
                Text("\(account.protocolType.rawValue) · \(account.host):\(account.port)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await store.parseCode(for: account) }
                } label: {
                    if isParsing {
                        ProgressView().scaleEffect(0.7)
                    } else {
                        Label("解析", systemImage: "wand.and.stars")
                            .font(.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isParsing)
            }

            // 验证码结果卡片：点击整块复制
            if let result = result {
                Button {
                    UIPasteboard.general.string = result.code
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: result.code == "未找到" || result.code == "失败"
                              ? "exclamationmark.triangle" : "number")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.code == "未找到" || result.code == "失败"
                                 ? result.code : "验证码：\(result.code)")
                                .font(.system(size: 16, weight: .bold, design: .monospaced))
                            if !result.subject.isEmpty {
                                Text(result.subject)
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if result.code != "未找到" && result.code != "失败" {
                            Label("复制", systemImage: "doc.on.doc")
                                .font(.caption2)
                        }
                    }
                    .padding(8)
                    .background(
                        (result.code == "未找到" || result.code == "失败")
                        ? Color.orange.opacity(0.12) : Color.green.opacity(0.12)
                    )
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }

            if !account.remark.isEmpty {
                Text(account.remark)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            Text(account.status.rawValue)
                .font(.caption2)
                .foregroundStyle(statusColor)
        }
    }

    private var statusColor: Color {
        switch account.status {
        case .online: return .green
        case .failed: return .red
        case .connecting: return .orange
        case .idle: return .gray
        }
    }
}

struct AddAccountView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var protocolType: MailProtocol = .imap
    @State private var host = ""
    @State private var port = "993"
    @State private var remark = ""

    var body: some View {
        AppNav {
            Form {
                Section("邮箱") {
                    TextField("邮箱地址", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                    SecureField("密码 / 授权码", text: $password)
                }
                Section("服务器") {
                    Picker("协议", selection: $protocolType) {
                        ForEach(MailProtocol.allCases) { Text($0.rawValue).tag($0) }
                    }
                    TextField("IMAP 主机", text: $host)
                        .textInputAutocapitalization(.never)
                    TextField("端口", text: $port)
                        .keyboardType(.numberPad)
                }
                Section("备注") {
                    TextField("可选", text: $remark)
                }
                Section {
                    Button {
                        save()
                        dismiss()
                    } label: {
                        Label("保存账号", systemImage: "checkmark.circle.fill")
                    }
                    .disabled(email.isEmpty || password.isEmpty || host.isEmpty)
                    Button("取消") { dismiss() }
                }
            }
            .navigationTitle("添加账号")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func save() {
        let account = MailAccount(
            email: email,
            password: password,
            protocolType: protocolType,
            host: host,
            port: Int(port) ?? 993,
            remark: remark
        )
        store.addAccount(account)
    }
}

// MARK: - 邮件列表

struct MailsView: View {
    @EnvironmentObject var store: AppStore
    @State private var searchText = ""
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable {
        case all = "全部"
        case unread = "未读"
        case attachment = "有附件"
    }

    private var filtered: [MailMessage] {
        var result = store.messages
        if !searchText.isEmpty {
            result = result.filter {
                $0.subject.localizedCaseInsensitiveContains(searchText) ||
                $0.from.localizedCaseInsensitiveContains(searchText) ||
                $0.accountEmail.localizedCaseInsensitiveContains(searchText)
            }
        }
        return result
    }

    var body: some View {
        AppNav {
            VStack(spacing: 0) {
                Picker("过滤", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                List {
                    Section {
                        Button {
                            Task { await store.syncMessages() }
                        } label: {
                            Label(store.isSyncing ? "同步中…" : "同步邮件", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(store.isSyncing)
                    }
                    Section("邮件列表") {
                        ForEach(filtered) { message in
                            MailRow(message: message)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("邮件")
            .searchable(text: $searchText, prompt: "关键词 / 发件人 / 账号")
            .overlay {
                if store.messages.isEmpty && !store.isSyncing {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("暂无邮件").font(.headline)
                        Text("先在账号页检测连接，再点同步拉取")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct MailRow: View {
    let message: MailMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(message.subject)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Text(message.date, format: .dateTime.month().day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(message.from)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack {
                Text(message.accountEmail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(message.snippet)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    // iOS 15 没有 ShareLink，统一走系统分享面板
    @State private var shareItems: [Any] = []
    @State private var showingShare = false

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(v)(\(b))"
    }

    var body: some View {
        AppNav {
            List {
                Section("取信通道") {
                    Toggle(isOn: $store.httpsOnly) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("强制使用 HTTPS 443 通道")
                            Text("IMAP 993 被网络拦截时开启，跳过超时等待，直接用 Graph / Outlook REST 取信")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("代理 IP") {
                    TextField("代理信息：host:端口:用户名:密码", text: $store.proxyInfo)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("IP 刷新链接", text: $store.refreshURL)
                        .font(.system(size: 11, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await store.refreshIP() }
                    } label: {
                        Label(store.refreshingIP ? "正在刷新…" : "立即刷新 IP",
                              systemImage: "network")
                    }
                    .disabled(store.refreshingIP)
                    if !store.ipRefreshLog.isEmpty {
                        Text(store.ipRefreshLog)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Section("批量操作") {
                    Button {
                        Task { await store.checkAllAccounts() }
                    } label: {
                        Label("批量检测全部账号", systemImage: "bolt.fill")
                    }
                }
                Section("导出") {
                    Button {
                        store.exportImportSheet()
                    } label: {
                        Label("生成导入表格 (xlsx)", systemImage: "tablecells")
                    }
                    if let url = store.exportURL {
                        Button {
                            shareItems = [url]
                            showingShare = true
                        } label: {
                            Label("分享最近导出的表格", systemImage: "square.and.arrow.up")
                        }
                        Text(url.lastPathComponent)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        shareItems = [store.exportCSV()]
                        showingShare = true
                    } label: {
                        Label("导出邮件清单 CSV", systemImage: "square.and.arrow.up")
                    }
                }
                Section("运行日志") {
                    Button {
                        UIPasteboard.general.string = store.logText
                    } label: {
                        Label("复制运行日志", systemImage: "doc.on.doc")
                    }
                    .disabled(store.logText.isEmpty)
                    Text(store.logText.isEmpty ? "暂无日志" : store.logText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
                Section("关于") {
                    Text("注册助手 \(appVersion) · iOS 15.0+ · 通过 TrollStore 安装")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .onChange(of: store.proxyInfo) { _ in store.saveSettings() }
            .onChange(of: store.refreshURL) { _ in store.saveSettings() }
            .sheet(isPresented: $showingShare) {
                ActivitySheet(items: shareItems)
            }
        }
    }
}
