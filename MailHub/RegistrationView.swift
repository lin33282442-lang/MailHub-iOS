import SwiftUI
import UIKit

/// 注册资料「翻页」视图：一次显示一个店铺，左右滑动或点上一页/下一页翻页。
/// 验证码不自动收，完全手动：点「取邮箱码」/「取手机码」按钮各取一次。
struct RegistrationView: View {
    @EnvironmentObject var store: AppStore

    @State private var page = 0
    @State private var showingPicker = false
    @State private var showingSettings = false
    @State private var shareURL: URL?
    @State private var showingShare = false
    @State private var pendingURLs: [URL] = []
    @State private var showingImportChoice = false
    @State private var showingClearConfirm = false
    @State private var showingJump = false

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
        AppNav {
            VStack(spacing: 0) {
                toolbar
                proxyPanel
                statusBar
                pageArea
                exportBar
                bottomBar
            }
            .background(
                // 点任何空白处都收键盘（键盘挡住卡片时最常用）
                Color(uiColor: .systemGroupedBackground)
                    .contentShape(Rectangle())
                    .onTapGesture { dismissKeyboard() }
            )
            .navigationTitle("注册资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 键盘上方常驻「收起」，万一空白处手势被系统吞掉也能关
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { dismissKeyboard() }
                }
            }
            .sheet(isPresented: $showingPicker) {
                DocumentPicker(
                    onPickMany: { urls in
                        // 等选择器完全关闭再处理，避免 iOS 16 上 presentation 冲突
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            // 账号池里还有旧号：先问「替换」还是「追加」，
                            // 否则旧账号会残留，导致数量变多、接码链接错位
                            if store.accounts.isEmpty {
                                store.importAuxFiles(urls)
                            } else {
                                pendingURLs = urls
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    showingImportChoice = true
                                }
                            }
                        }
                    },
                    onDone: { showingPicker = false }
                )
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView().environmentObject(store)
            }
            .sheet(isPresented: $showingJump) {
                PageJumpSheet(profiles: store.profiles, current: page) { idx in
                    page = idx
                }
            }
            .sheet(isPresented: $showingShare) {
                if let url = shareURL {
                    ActivitySheet(items: [url])
                }
            }
            .sheet(item: $store.pendingImport) { result in
                ImportPreviewView(result: result).environmentObject(store)
            }
            .confirmationDialog(
                "邮箱账号里已有 \(store.accounts.count) 个旧号，本次导入怎么处理？",
                isPresented: $showingImportChoice,
                titleVisibility: .visible
            ) {
                Button("替换：清空旧账号，只留本次导入的") {
                    let urls = pendingURLs
                    pendingURLs = []
                    store.importAuxFiles(urls, replacingAccounts: true)
                }
                Button("追加：保留旧账号，合并导入") {
                    let urls = pendingURLs
                    pendingURLs = []
                    store.importAuxFiles(urls)
                }
                Button("取消", role: .cancel) { pendingURLs = [] }
            } message: {
                Text("追加会把新旧账号混在一起：店铺数量变多，手机号和邮箱还会错位。换新一批资料请选「替换」。")
            }
            .confirmationDialog(
                "确定清空全部？",
                isPresented: $showingClearConfirm,
                titleVisibility: .visible
            ) {
                Button("清空 \(store.accounts.count) 个邮箱账号和全部资料", role: .destructive) {
                    store.clearProfiles()
                    page = 0
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("邮箱账号、接码链接、店铺资料会一起删掉，本机内不可恢复。")
            }
            .onChange(of: store.profiles.count) { _ in
                if page >= store.profiles.count { page = max(0, store.profiles.count - 1) }
            }
        }
    }

    // MARK: - 顶部工具条

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                showingPicker = true
            } label: {
                Label("选择资料", systemImage: "folder.badge.plus")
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
                    Label("提取全部手机验证码", systemImage: "message.fill")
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
                    Button {
                        // 菜单收起后再弹分享面板，iOS 15 上立刻弹会被菜单动画吞掉
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                            shareURL = url
                            showingShare = true
                        }
                    } label: {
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
                    showingClearConfirm = true
                } label: {
                    Label("清空全部（账号 + 资料）", systemImage: "trash")
                }
            } label: {
                Label("更多", systemImage: "ellipsis.circle").font(.caption)
            }
            .controlSize(.small)

            Spacer(minLength: 4)
            Text("\(store.profiles.count) 店铺 · \(appVersion)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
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

    // MARK: - 页码

    private var statusBar: some View {
        HStack(spacing: 8) {
            // 小圆点也做成可点：以前点它没反应，会以为「按键不灵」
            Button {
                openJump()
            } label: {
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
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.profiles.isEmpty)

            Button {
                openJump()
            } label: {
                HStack(spacing: 3) {
                    Text("第 \(store.profiles.isEmpty ? 0 : page + 1) / \(store.profiles.count) 页")
                        .font(.caption2.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.13))
                .clipShape(Capsule())
                // 手指按不到 18pt 高的小胶囊，把可点范围撑到 30pt 以上
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.profiles.isEmpty)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private func openJump() {
        guard !store.profiles.isEmpty else { return }
        dismissKeyboard()
        showingJump = true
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
                .contentShape(Rectangle())
                .onTapGesture { dismissKeyboard() }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .dismissKeyboardOnScroll()
            .clipped()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        // 横向拖动翻页，纵向留给滚动
        // 触发距离设大一些：手指轻点卡片上的按钮时常带 10~30pt 抖动，
        // 距离太小时会被当成滑动，把这次点击吃掉（表现为「点不准」）
        .simultaneousGesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.5 else { return }
                    if dx < -60 { goNext() }
                    else if dx > 60 { goPrev() }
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

    // MARK: - 一键导出（已取码 / 全部店铺 xlsx + 未取码 TXT）

    /// 有邮箱码就算可取：手机码没取到也照样导出，只是手机号另存 TXT
    private var mailReadyCount: Int {
        store.profiles.filter { AppStore.isRealCode($0.mailCode) }.count
    }

    private var exportBar: some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Button {
                    exportStores(mailReadyOnly: true)
                } label: {
                    Label("导出已取码 · \(mailReadyCount)", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(mailReadyCount > 0 ? Color.green : Color.secondary)
                .controlSize(.regular)
                .disabled(mailReadyCount == 0)

                Button {
                    exportStores(mailReadyOnly: false)
                } label: {
                    Label("全部店铺 · \(store.profiles.count)", systemImage: "tray.full")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.blue)
                .controlSize(.regular)
                .disabled(store.profiles.isEmpty)
            }

            Text(store.exportNotice.isEmpty
                 ? "有邮箱码就能导出；没取到手机码的号自动存 TXT，不弹窗"
                 : store.exportNotice)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 2)
    }

    private func exportStores(mailReadyOnly: Bool) {
        dismissKeyboard()
        let result = store.exportProfiles(requireMailCode: mailReadyOnly)
        if let url = result.xlsx {
            shareURL = url
            showingShare = true
        }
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
        dismissKeyboard()
    }

    private func goPrev() {
        guard page > 0 else { return }
        page -= 1
        dismissKeyboard()
    }

    /// 点空白处收键盘：统一 resign 掉当前第一响应者
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
}

// MARK: - 跳到指定页

/// 点页码弹出的面板：上面输页码直接跳，下面整张列表点哪行跳哪页。
private struct PageJumpSheet: View {
    let profiles: [RegistrationProfile]
    let current: Int
    let onJump: (Int) -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var text = ""
    @FocusState private var focused: Bool

    private var typedIndex: Int? {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)),
              n >= 1, n <= profiles.count else { return nil }
        return n - 1
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("跳到第几页")
                    .font(.headline)
                Spacer()
                Button("关闭") { presentationMode.wrappedValue.dismiss() }
                    .font(.subheadline)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "number")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("1 - \(profiles.count)", text: $text)
                        .keyboardType(.numberPad)
                        .font(.system(size: 15, design: .monospaced))
                        .focused($focused)
                    if !text.isEmpty {
                        Button {
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(9)

                Button("跳转") {
                    if let idx = typedIndex { jump(idx) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(typedIndex == nil)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            HStack(spacing: 8) {
                quickButton("首页") { jump(0) }
                quickButton("上一页") { jump(current - 1) }
                quickButton("下一页") { jump(current + 1) }
                quickButton("末页") { jump(profiles.count - 1) }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider()

            ScrollViewReader { sp in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(profiles.indices, id: \.self) { i in
                            row(i)
                                .contentShape(Rectangle())
                                .onTapGesture { jump(i) }
                                .id(i)
                        }
                    }
                }
                .onAppear {
                    // 等列表完成布局再滚到当前页，否则第一次打开会停在顶部
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        sp.scrollTo(current, anchor: .center)
                    }
                }
            }
        }
    }

    private func row(_ i: Int) -> some View {
        let p = profiles[i]
        let done = AppStore.isRealCode(p.mailCode) && AppStore.isRealCode(p.phoneCode)
        return HStack(spacing: 8) {
            Text("\(i + 1)")
                .font(.system(size: 12, weight: i == current ? .bold : .regular,
                              design: .monospaced))
                .foregroundStyle(i == current ? Color.accentColor : .secondary)
                .frame(width: 34, alignment: .trailing)
            Text(p.email.isEmpty ? "（无邮箱）" : p.email)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(i == current ? Color.accentColor : .primary)
            Spacer(minLength: 4)
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12))
                .foregroundStyle(done ? Color.green : Color.secondary.opacity(0.35))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(i == current
                    ? Color.accentColor.opacity(0.08)
                    : Color(uiColor: .systemBackground))
    }

    private func quickButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func jump(_ i: Int) {
        guard i >= 0, i < profiles.count else { return }
        focused = false
        onJump(i)
        presentationMode.wrappedValue.dismiss()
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
            .padding(.vertical, 3)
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
                .frame(height: 28)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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
        add("店铺邮箱", profile.email)
        add("密码", AppStore.registrationPassword)
        add("邮编", profile.zip)
        add("电话", profile.phone)
        add("接码链接", profile.smsURL)
        if AppStore.isRealCode(profile.mailCode) { add("邮箱验证码", profile.mailCode) }
        if AppStore.isRealCode(profile.phoneCode) { add("手机验证码", profile.phoneCode) }
        return rows.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                    Image(systemName: "message.fill")
                        .imageScale(.small).foregroundStyle(.green)
                }
            }
            Divider()
            CopyRow(label: "姓名", value: fullName)
            CopyRow(label: "店铺名", value: profile.storeName)
            CopyRow(label: "店铺邮箱", value: profile.email, mono: true)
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
        }
        .padding(14)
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

/// 系统分享面板（导出后一键弹出，不用再点一次「分享」）
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad 上不给 popover 锚点会崩，加一层保护
        if let pop = vc.popoverPresentationController {
            pop.sourceView = UIView()
            pop.permittedArrowDirections = []
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
