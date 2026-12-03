import SwiftUI
import UIKit

/// 注册资料「翻页」视图：一次显示一个店铺，左右滑动或点上一页/下一页翻页。
/// 翻到任一页会立即收取双码；之后每 5 秒在后台自动补收一次，
/// 邮箱码与手机码都出码后自动停止轮询。
struct RegistrationView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var page = 0
    @State private var forward = true
    @State private var showingPicker = false
    @State private var showingSettings = false
    @State private var autoFetch = true
    @State private var pollNonce = 0
    @State private var pollMessage = "等待资料"
    @State private var wasInBackground = false
    @State private var bgTask: UIBackgroundTaskIdentifier = .invalid
    @State private var searchText = ""
    @State private var searchOpen = false
    @FocusState private var searchFocused: Bool

    private var currentProfile: RegistrationProfile? {
        guard !store.profiles.isEmpty, page >= 0, page < store.profiles.count else { return nil }
        return store.profiles[page]
    }

    /// 换页 / 开关 / 手动重来 / 回到前台 都会重启轮询任务；取到码不会重启（id 不变）
    private var pollKey: String {
        "\(currentProfile?.id.uuidString ?? "none")-\(autoFetch ? 1 : 0)-\(pollNonce)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                toolbar
                searchBar
                if searchOpen && !searchText.isEmpty {
                    searchResults
                }
                statusBar
                pageArea
                bottomBar
                Text("左右滑动也可翻页 · 翻页即自动收双码 · 每 5 秒轮询，出码自动停止")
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
            .task(id: pollKey) {
                await runPolling(for: currentProfile?.id, enabled: autoFetch)
            }
            .onChange(of: store.profiles.count) { _ in
                if page >= store.profiles.count { page = max(0, store.profiles.count - 1) }
            }
            .onChange(of: scenePhase) { phase in
                handleScene(phase)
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
                Text("邮箱 \(store.accounts.count) · 接码 \(store.phoneLinks.count) · 邮编 \(store.zipCodes.count)")
                    .font(.caption)
                Divider()
                Button {
                    store.buildProfiles()
                    page = 0
                    pollNonce += 1
                } label: {
                    Label("重新生成店铺资料", systemImage: "arrow.clockwise")
                }
                Button {
                    if let p = currentProfile { store.resetCodes(for: p.id) }
                    pollNonce += 1
                } label: {
                    Label("立即重收本页双码", systemImage: "arrow.triangle.2.circlepath")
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
            Text("\(store.profiles.count) 店铺")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - 搜索店铺

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("搜索店铺：姓名 / 邮箱 / 店名 / 电话 / 邮编 / 编号", text: $searchText)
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
        forward = idx >= page
        page = idx
        searchOpen = false
        searchFocused = false
    }

    // MARK: - 页码与轮询状态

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
            Circle()
                .fill(autoFetch ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(pollMessage)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Toggle("", isOn: $autoFetch)
                .labelsHidden()
                .scaleEffect(0.72)
                .frame(width: 38)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - 翻页区

    private var pageArea: some View {
        GeometryReader { geo in
            ZStack {
                if let profile = currentProfile {
                    PageCard(profile: profile)
                        .id(profile.id)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .transition(.asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                } else {
                    emptyCard
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .animation(.spring(response: 0.33, dampingFraction: 0.86), value: page)
        .gesture(
            DragGesture(minimumDistance: 45)
                .onEnded { value in
                    if value.translation.width < -50 { goNext() }
                    else if value.translation.width > 50 { goPrev() }
                }
        )
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("还没有注册资料").font(.headline)
            Text("点上方「选择资料文件」，一次选 3 个文件：\n邮箱账号 TXT、接码链接 TXT、邮编库 TXT。\n按内容自动识别，导入后自动生成资料卡片。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("选择资料文件") { showingPicker = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                Label("下一页 · 自动收双码", systemImage: "chevron.right")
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
        forward = true
        page += 1
    }

    private func goPrev() {
        guard page > 0 else { return }
        forward = false
        page -= 1
    }

    // MARK: - 5 秒自动收码（双码齐全自动停止）

    @MainActor
    private func setPollMessage(_ text: String) {
        pollMessage = text
    }

    private func runPolling(for id: UUID?, enabled: Bool) async {
        guard enabled, let id = id else {
            await setPollMessage(enabled ? "等待资料" : "自动收码已暂停")
            return
        }
        var round = 0
        while !Task.isCancelled {
            if await store.bothCodesReady(for: id) {
                await setPollMessage("✓ 双码齐全，已自动停止")
                return
            }
            round += 1
            await setPollMessage(round == 1
                                 ? "正在收取双码…"
                                 : "自动收码中 · 第 \(round) 次 / 5 秒")
            await store.fetchMissingCodes(for: id)
            if await store.bothCodesReady(for: id) {
                await setPollMessage("✓ 双码齐全，已自动停止")
                return
            }
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                return   // 换页 / 关闭开关 / 页面消失时任务被取消
            }
        }
    }

    /// 切后台时申请一段后台执行时间，让轮询尽量继续；回到前台立即补收一次
    private func handleScene(_ phase: ScenePhase) {
        switch phase {
        case .background:
            wasInBackground = true
            if bgTask != .invalid { return }
            var identifier: UIBackgroundTaskIdentifier = .invalid
            identifier = UIApplication.shared.beginBackgroundTask(withName: "MailHubAutoCode") {
                UIApplication.shared.endBackgroundTask(identifier)
            }
            bgTask = identifier
        case .active:
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
            // 只有真正从后台返回才补收，避免首次启动时重复请求
            if wasInBackground {
                wasInBackground = false
                pollNonce += 1
            }
        default:
            break
        }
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

// MARK: - 姓名：大写字母处分割、分行留白，但整块点击复制完整姓名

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
            HStack(alignment: .top, spacing: 8) {
                Text("姓名")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                    .padding(.top, 3)

                VStack(alignment: .leading, spacing: 0) {
                    if parts.isEmpty {
                        Text("—")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(parts.indices, id: \.self) { idx in
                            Text(parts[idx])
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.primary)
                            if idx < parts.count - 1 {
                                Color.clear.frame(height: 16)   // 分割后的「空行」
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: flashed ? "checkmark.circle.fill" : "doc.on.doc")
                    .imageScale(.small)
                    .foregroundStyle(flashed ? .green : .blue)
                    .padding(.top, 3)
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

// MARK: - 验证码单元：数字点一下就复制，右侧按钮单独提取

private struct CodeBox: View {
    let title: String
    let code: String
    let loading: Bool
    let onFetch: () async -> Void
    @State private var flashed = false

    private var isReal: Bool { AppStore.isRealCode(code) }
    private var display: String { code.isEmpty ? "未提取" : code }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Button {
                    guard isReal else { return }
                    UIPasteboard.general.string = code
                    flashed = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { flashed = false }
                } label: {
                    HStack(spacing: 4) {
                        if loading {
                            ProgressView().scaleEffect(0.6)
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
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isReal || loading)
            }
            Spacer(minLength: 2)
            Button {
                Task { await onFetch() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .imageScale(.small)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(loading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isReal ? Color.green.opacity(0.10) : Color.secondary.opacity(0.07))
        .cornerRadius(8)
    }
}

// MARK: - 一页 = 一个店铺的资料卡片

private struct PageCard: View {
    @EnvironmentObject var store: AppStore
    let profile: RegistrationProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("#\(profile.index)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12))
                    .cornerRadius(5)
                CopyableHeadline(text: profile.email, mono: true)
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
            NameRows(name: profile.name)
            CopyRow(label: "店铺名", value: profile.storeName)
            CopyRow(label: "邮箱密码", value: store.password(for: profile.email))
            CopyRow(label: "邮编", value: profile.zip)
            CopyRow(label: "电话", value: profile.phone)
            HStack(alignment: .top, spacing: 8) {
                CodeBox(
                    title: "邮箱验证码",
                    code: profile.mailCode,
                    loading: store.busyMailCodes.contains(profile.id),
                    onFetch: { await store.fetchMailCode(for: profile.id) }
                )
                CodeBox(
                    title: "手机验证码",
                    code: profile.phoneCode,
                    loading: store.busyPhoneCodes.contains(profile.id),
                    onFetch: { await store.fetchPhoneCode(for: profile.id) }
                )
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 6, y: 2)
    }
}
