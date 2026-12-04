import SwiftUI
import UIKit

/// 注册资料「翻页」视图：一次显示一个店铺，左右滑动或点上一页/下一页翻页。
/// 验证码不自动收，完全手动：点「取邮箱码」/「取手机码」按钮各取一次。
struct RegistrationView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var lastScenePhase: ScenePhase = .active
    @State private var page = 0
    @State private var showingPicker = false
    @State private var showingSettings = false
    @State private var searchText = ""
    @State private var searchOpen = false
    @FocusState private var searchFocused: Bool

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(v)(\(b))"
    }

    private var currentProfile: RegistrationProfile? {
        guard !store.profiles.isEmpty, page >= 0, page < store.profiles.count else { return nil }
        return store.profiles[page]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                toolbar
                proxyPanel
                searchBar
                if searchOpen && !searchText.isEmpty {
                    searchResults
                }
                statusBar
                pageArea
                bottomBar
                Text("左右滑动也可翻页 · 验证码手动点「取邮箱码」/「取手机码」获取")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("注册资料")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingPicker) {
                DocumentPicker(
                    onPickMany: { urls in
                        // 等选择器完全关闭再处理，避免 iOS 16 上 presentation 冲突
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            store.importAuxFiles(urls)
                        }
                    },
                    onDone: { showingPicker = false }
                )
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView().environmentObject(store)
            }
            .sheet(item: $store.pendingImport) { result in
                ImportPreviewView(result: result).environmentObject(store)
            }
            .onChange(of: store.profiles.count) { _ in
                if page >= store.profiles.count { page = max(0, store.profiles.count - 1) }
            }
            .onChange(of: scenePhase) { phase in
                let previous = lastScenePhase
                lastScenePhase = phase
                // 只有「从后台回来」才算粘完了一项；控制中心、来电之类的 .inactive 不算
                guard phase == .active, previous == .background else { return }
                guard store.pasteProfileID != nil, !store.pasteItems.isEmpty else { return }
                store.autoAdvancePaste()
                if store.pasteAutoReturn { store.returnToVinted() }
            }
        }
    }

    // MARK: - 顶部工具条

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                showingPicker = true
            } label: {
                Label("选择资料文件（可多选，自动识别）", systemImage: "folder.badge.plus")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Menu {
                Text("邮箱 \(store.accounts.count) · 接码 \(store.phoneLinks.count)")
                    .font(.caption)
                Divider()
                Button {
                    store.buildProfiles()
                    page = 0
                } label: {
                    Label("重新生成店铺资料", systemImage: "arrow.clockwise")
                }
                Button {
                    if let p = currentProfile {
                        Task {
                            await store.fetchMailCode(for: p.id)
                            await store.fetchPhoneCode(for: p.id)
                        }
                    }
                } label: {
                    Label("收取本页双码（各一次）", systemImage: "arrow.triangle.2.circlepath")
                }
                Divider()
                Button {
                    Task { await store.fetchAllMailCodes() }
                } label: {
                    Label("提取全部邮箱验证码", systemImage: "envelope.badge.fill")
                }
                Button {
                    Task { await store.fetchAllPhoneCodes() }
                } label: {
                    Label("提取全部手机验证码", systemImage: "message.badge.fill")
                }
                Button {
                    Task { await store.refreshIP() }
                } label: {
                    Label("刷新 IP 链接", systemImage: "network")
                }
                Button {
                    store.exportImportSheet()
                } label: {
                    Label("重新导出导入表格", systemImage: "square.and.arrow.down")
                }
                if let url = store.exportURL {
                    ShareLink(item: url) {
                        Label("分享导入表格 (xlsx)", systemImage: "tablecells")
                    }
                }
                Divider()
                Button {
                    showingSettings = true
                } label: {
                    Label("设置 / 运行日志 / HTTPS 通道", systemImage: "gearshape")
                }
                Button(role: .destructive) {
                    store.clearProfiles()
                    page = 0
                } label: {
                    Label("清空资料", systemImage: "trash")
                }
            } label: {
                Label("更多", systemImage: "ellipsis.circle").font(.caption)
            }
            .controlSize(.small)

            Spacer(minLength: 4)
            Text("\(store.profiles.count) 店铺 · \(appVersion)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - 代理 / IP 面板（常驻首页，随时改随时刷）

    /// 刷新长条的文字颜色：成功绿、失败红、其它跟随主题
    private var barTextColor: Color {
        if store.refreshingIP { return .accentColor }
        guard let ok = store.ipRefreshOK else { return .accentColor }
        return ok ? Color.green : Color.red
    }

    /// 刷新长条的底色
    private var barBackground: Color {
        if store.refreshingIP { return Color.accentColor.opacity(0.35) }
        guard let ok = store.ipRefreshOK else { return Color.accentColor.opacity(0.16) }
        return ok ? Color.green.opacity(0.16) : Color.red.opacity(0.14)
    }

    private var proxyPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 第 1 行：IP
            HStack(spacing: 6) {
                Text("IP")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .leading)
                TextField("host:端口:用户名:密码", text: $store.proxyInfo)
                    .font(.system(size: 11, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
            }

            // 第 2 行：刷新链接
            HStack(spacing: 6) {
                Text("刷新")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .leading)
                TextField("IP 刷新链接", text: $store.refreshURL)
                    .font(.system(size: 11, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
            }

            // 刷新行下面：手动点一次刷一次，结果直接显示在这条长条里
            // 用 onTapGesture 而不是 Button：Button 被外层手势打断时会「点了没反应」
            HStack(spacing: 5) {
                if store.refreshingIP {
                    ProgressView().scaleEffect(0.55).frame(width: 13, height: 13)
                    Text(store.ipRefreshStatus.isEmpty ? "刷新中…" : store.ipRefreshStatus)
                } else if let ok = store.ipRefreshOK {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(store.ipRefreshStatus)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Text("点击刷新")
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(barTextColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(barBackground)
            .cornerRadius(6)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !store.refreshingIP else { return }
                store.beginIPRefresh()
            }
            .accessibilityAddTraits(.isButton)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(9)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .onChange(of: store.proxyInfo) { _ in store.saveSettings() }
        .onChange(of: store.refreshURL) { _ in store.saveSettings() }
    }

    // MARK: - 搜索店铺

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("", text: $searchText)
                .font(.caption)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { searchOpen = true }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchOpen = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(9)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .onChange(of: searchText) { _ in searchOpen = true }
    }

    private var matches: [RegistrationProfile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let bare = q.hasPrefix("#") ? String(q.dropFirst()) : q
        return store.profiles.filter { p in
            if p.name.localizedCaseInsensitiveContains(q) { return true }
            if p.storeName.localizedCaseInsensitiveContains(q) { return true }
            if p.email.localizedCaseInsensitiveContains(q) { return true }
            if p.zip.contains(bare) { return true }
            if p.phone.contains(bare) { return true }
            if String(p.index) == bare { return true }
            return false
        }
    }

    private var searchResults: some View {
        let list = matches
        return VStack(alignment: .leading, spacing: 0) {
            if list.isEmpty {
                Text("没有匹配的店铺")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list.prefix(60)) { p in
                            Button {
                                jump(to: p)
                            } label: {
                                HStack(spacing: 8) {
                                    Text("#\(p.index)")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 34, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(ProfileGenerator.nameParts(p.name).joined(separator: " "))
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Text(p.email)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 2)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
        }
        .padding(.vertical, 2)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private func jump(to p: RegistrationProfile) {
        guard let idx = store.profiles.firstIndex(where: { $0.id == p.id }) else { return }
        page = idx
        searchOpen = false
        searchFocused = false
    }

    // MARK: - 页码

    private var statusBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<min(store.profiles.count, 12), id: \.self) { i in
                    Circle()
                        .fill(i == page ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(width: i == page ? 7 : 5, height: i == page ? 7 : 5)
                }
                if store.profiles.count > 12 {
                    Text("…").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text("第 \(store.profiles.isEmpty ? 0 : page + 1) / \(store.profiles.count) 页")
                .font(.caption2.weight(.semibold))
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - 翻页区

    private var pageArea: some View {
        // 卡片放进 ScrollView：资料多、键盘弹出、字号放大时也不会有内容压到
        // 下方「上一页 / 下一页」按钮上
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    if let profile = currentProfile {
                        PageCard(profile: profile)
                            .id(profile.id)
                    } else {
                        emptyCard
                            .frame(minHeight: max(geo.size.height - 8, 240))
                    }
                }
                .frame(width: geo.size.width)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        // 横向拖动翻页，纵向留给滚动
        .simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < -50 { goNext() }
                    else if value.translation.width > 50 { goPrev() }
                }
        )
        .animation(.spring(response: 0.33, dampingFraction: 0.86), value: page)
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("还没有注册资料").font(.headline)
            Text("点上方「选择资料文件」。邮箱和接码链接可以分开选，\n也可以写在同一个 TXT 里，逐行自动识别。\n邮编已内置 510 个美国邮编，随机不重复分配，不用导入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("选择资料文件") { showingPicker = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 底部翻页按钮

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                goPrev()
            } label: {
                Label("上一页", systemImage: "chevron.left")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(page <= 0)

            Button {
                goNext()
            } label: {
                Label("下一页", systemImage: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(page >= store.profiles.count - 1)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func goNext() {
        guard page < store.profiles.count - 1 else { return }
        page += 1
    }

    private func goPrev() {
        guard page > 0 else { return }
        page -= 1
    }
}

// MARK: - 单字段：点击即复制

private struct CopyRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    @State private var flashed = false

    private var shown: String { value.isEmpty ? "—" : value }

    var body: some View {
        Button {
            guard !value.isEmpty else { return }
            UIPasteboard.general.string = value
            flashed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { flashed = false }
        } label: {
            HStack(spacing: 8) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                Text(shown)
                    .font(mono ? .system(size: 12, design: .monospaced)
                               : .system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(value.isEmpty ? .secondary : .primary)
                Spacer(minLength: 4)
                Image(systemName: flashed ? "checkmark.circle.fill" : "doc.on.doc")
                    .imageScale(.small)
                    .foregroundStyle(flashed ? .green : .blue)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(value.isEmpty)
    }
}

// MARK: - 姓名：一行显示（各段空格连接），整块点击复制完整姓名

private struct NameRows: View {
    let name: String
    @State private var flashed = false

    private var parts: [String] { ProfileGenerator.nameParts(name) }
    private var joined: String { parts.joined(separator: " ") }

    var body: some View {
        Button {
            guard !joined.isEmpty else { return }
            UIPasteboard.general.string = joined
            flashed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { flashed = false }
        } label: {
            HStack(spacing: 8) {
                Text("姓名")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)

                Text(joined.isEmpty ? "—" : joined)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(joined.isEmpty ? .secondary : .primary)

                Spacer(minLength: 4)

                Image(systemName: flashed ? "checkmark.circle.fill" : "doc.on.doc")
                    .imageScale(.small)
                    .foregroundStyle(flashed ? .green : .blue)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(joined.isEmpty)
    }
}

// MARK: - 标题：点一下复制（页码后面显示邮箱）

private struct CopyableHeadline: View {
    let text: String
    var mono: Bool = false
    @State private var flashed = false

    var body: some View {
        Button {
            guard !text.isEmpty else { return }
            UIPasteboard.general.string = text
            flashed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { flashed = false }
        } label: {
            HStack(spacing: 5) {
                Text(text.isEmpty ? "—" : text)
                    .font(mono
                          ? .system(size: 12.5, weight: .semibold, design: .monospaced)
                          : .system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .truncationMode(.middle)
                Image(systemName: flashed ? "checkmark.circle.fill" : "doc.on.doc")
                    .imageScale(.small)
                    .foregroundStyle(flashed ? .green : .blue)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 验证码单元：数字点一下就复制，下方是「取邮箱码 / 取手机码」按钮

private struct CodeBox: View {
    let title: String
    let action: String
    let code: String
    /// 失败原因（空串表示没有），点一下可复制
    var note: String = ""
    let loading: Bool
    let onFetch: () async -> Void
    @State private var flashed = false

    private var isReal: Bool { AppStore.isRealCode(code) }
    private var display: String { code.isEmpty ? "未提取" : code }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: 13, alignment: .leading)

            // 验证码 / 未提取：固定 24 高，转圈时也不会把卡片撑高
            Button {
                guard isReal else { return }
                UIPasteboard.general.string = code
                flashed = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { flashed = false }
            } label: {
                HStack(spacing: 4) {
                    if loading {
                        ProgressView().scaleEffect(0.55)
                    } else {
                        Text(display)
                            .font(isReal
                                  ? .system(size: 19, weight: .bold, design: .monospaced)
                                  : .system(size: 11))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(isReal ? .green : .secondary)
                        if isReal {
                            Image(systemName: flashed ? "checkmark.circle.fill" : "doc.on.doc")
                                .imageScale(.small)
                                .foregroundStyle(flashed ? .green : .blue)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isReal || loading)

            Button {
                Task { await onFetch() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .semibold))
                    Text(action).font(.system(size: 10.5, weight: .medium))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(loading)

            // 备注始终占两行位置：空着也留白，两个框永远一样高、点取码也不变高
            Button {
                guard !note.isEmpty, !isReal else { return }
                UIPasteboard.general.string = note
            } label: {
                Text(note.isEmpty ? " " : note)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.red.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading)
                    .opacity(note.isEmpty || isReal ? 0 : 1)
            }
            .buttonStyle(.plain)
            .disabled(note.isEmpty || isReal)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(isReal ? Color.green.opacity(0.10) : Color.secondary.opacity(0.07))
        .cornerRadius(8)
    }
}

// MARK: - 一页 = 一个店铺的资料卡片

private struct PageCard: View {
    @EnvironmentObject var store: AppStore
    let profile: RegistrationProfile
    @State private var flashedName = false

    private var fullName: String {
        ProfileGenerator.nameParts(profile.name).joined(separator: " ")
    }

    /// 整张卡片的全部资料，点标题一次性复制（标签：值，每行一条）
    private var allFieldsText: String {
        var rows: [String] = []
        func add(_ label: String, _ value: String) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { return }
            rows.append("\(label)：\(v)")
        }
        add("姓名", fullName)
        add("店铺名", profile.storeName)
        add("邮箱", profile.email)
        add("密码", AppStore.registrationPassword)
        add("邮编", profile.zip)
        add("电话", profile.phone)
        add("接码链接", profile.smsURL)
        if AppStore.isRealCode(profile.mailCode) { add("邮箱验证码", profile.mailCode) }
        if AppStore.isRealCode(profile.phoneCode) { add("手机验证码", profile.phoneCode) }
        return rows.joined(separator: "\n")
    }


    /// 连续粘贴面板：一次复制一项，切到目标 App 粘贴后回来点一下换下一项。
    /// 只用系统剪贴板，不模拟点击、不注入目标 App。
    @ViewBuilder
    private var pastePanel: some View {
        if store.pasteProfileID == profile.id, !store.pasteItems.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.blue)
                    Text("连续粘贴")
                        .font(.system(size: 12, weight: .heavy))
                    Text(store.pasteProgressText)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button {
                        store.stopPasteMode()
                    } label: {
                        Text("退出")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if let cur = store.pasteCurrent {
                    // 当前项：点一下重新复制（有时剪贴板被别的内容顶掉了）
                    Button {
                        UIPasteboard.general.string = cur.value
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        HStack(spacing: 6) {
                            Text(cur.label)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)
                            Text(cur.value)
                                .font(cur.mono
                                      ? .system(size: 13, weight: .bold, design: .monospaced)
                                      : .system(size: 13, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                                .foregroundStyle(.blue)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 34)
                        .background(Color.blue.opacity(0.08))
                        .cornerRadius(7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    store.pasteNext()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: store.pasteFinished
                              ? "checkmark.circle.fill" : "arrow.down.doc.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(store.pasteFinished
                             ? "全部复制完成"
                             : (store.pasteNextItem.map { "复制下一项：\($0.label)" }
                                ?? "这是最后一项，点此结束"))
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(store.pasteFinished ? Color.green : Color.blue)
                    .cornerRadius(7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    Button {
                        store.pastePrev()
                    } label: {
                        Text("上一项")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(store.pasteIndex == 0)

                    Button {
                        store.copyCurrentAndReturn()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9, weight: .semibold))
                            Text("复制并回 Vinted")
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Toggle(isOn: $store.pasteAutoReturn) {
                    Text("切回来自动换下一项并跳回 Vinted")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(9)
            .background(Color(uiColor: .tertiarySystemGroupedBackground))
            .cornerRadius(9)
        } else {
            Button {
                store.startPasteMode(for: profile)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("连续粘贴（一项一项复制）")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.blue)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color.blue.opacity(0.08))
                .cornerRadius(7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button {
                    let text = allFieldsText
                    guard !text.isEmpty else { return }
                    UIPasteboard.general.string = text
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    flashedName = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { flashedName = false }
                } label: {
                    HStack(spacing: 6) {
                        Text("注册资料\(profile.index)")
                            .font(.system(size: 19, weight: .heavy))
                        Image(systemName: flashedName ? "checkmark.circle.fill" : "doc.on.doc")
                            .imageScale(.small)
                            .foregroundStyle(flashedName ? .green : .blue)
                        if flashedName {
                            Text("已复制全部")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.green)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                if AppStore.isRealCode(profile.mailCode) {
                    Image(systemName: "envelope.badge.fill")
                        .imageScale(.small).foregroundStyle(.green)
                }
                if AppStore.isRealCode(profile.phoneCode) {
                    Image(systemName: "message.badge.fill")
                        .imageScale(.small).foregroundStyle(.green)
                }
            }
            Divider()
            CopyRow(label: "姓名", value: fullName)
            CopyRow(label: "店铺名", value: profile.storeName)
            CopyRow(label: "邮箱", value: profile.email, mono: true)
            CopyRow(label: "密码", value: AppStore.registrationPassword, mono: true)
            CopyRow(label: "邮编", value: profile.zip)
            CopyRow(label: "电话", value: profile.phone)
            HStack(alignment: .top, spacing: 8) {
                CodeBox(
                    title: "邮箱验证码",
                    action: "取邮箱码",
                    code: profile.mailCode,
                    note: store.note(for: profile.id, mail: true),
                    loading: store.busyMailCodes.contains(profile.id),
                    onFetch: { await store.fetchMailCode(for: profile.id) }
                )
                CodeBox(
                    title: "手机验证码",
                    action: "取手机码",
                    code: profile.phoneCode,
                    note: store.note(for: profile.id, mail: false),
                    loading: store.busyPhoneCodes.contains(profile.id),
                    onFetch: { await store.fetchPhoneCode(for: profile.id) }
                )
            }
            pastePanel
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 6, y: 2)
    }
}
