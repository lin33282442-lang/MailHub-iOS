import SwiftUI
import UIKit

/// 单页「注册资料」：对齐 PC 端工具的表格预览，一行一个店铺，
/// 姓名 / 店铺名 / 邮箱 / 邮箱密码 / 邮编 / 电话 全部点击即复制，
/// 邮箱验证码与手机验证码各自提取、点击即复制。
struct RegistrationView: View {
    @EnvironmentObject var store: AppStore
    @State private var showingPicker = false
    @State private var showingSettings = false

    private var readyMailCodes: Int {
        store.profiles.filter { isRealCode($0.mailCode) }.count
    }
    private var readyPhoneCodes: Int {
        store.profiles.filter { isRealCode($0.phoneCode) }.count
    }

    private func isRealCode(_ code: String) -> Bool {
        !code.isEmpty && !["失败", "暂无短信", "无链接", "未提取"].contains(code)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showingPicker = true
                    } label: {
                        Label("选择资料文件（可多选，自动识别）", systemImage: "doc.badge.plus")
                    }
                    StatusRow(title: "邮箱账号", icon: "envelope", count: store.accounts.count)
                    StatusRow(title: "接码链接", icon: "message", count: store.phoneLinks.count)
                    StatusRow(title: "邮编库", icon: "map", count: store.zipCodes.count)
                    HStack {
                        Button("重新生成店铺资料") { store.buildProfiles() }
                            .disabled(store.accounts.isEmpty)
                        Spacer()
                        Button("清空资料") { store.clearProfiles() }
                            .foregroundStyle(.red)
                    }
                    .font(.caption)
                } header: {
                    Text("资料文件")
                } footer: {
                    Text("一次选 3 个文件即可：邮箱账号 TXT/XLSX、接码链接 TXT、邮编 TXT。按内容自动分类，导入后自动生成资料。")
                }

                Section {
                    Button {
                        Task { await store.fetchAllMailCodes() }
                    } label: {
                        Label("提取全部邮箱验证码", systemImage: "envelope.badge.fill")
                    }
                    .disabled(store.profiles.isEmpty)
                    Button {
                        Task { await store.fetchAllPhoneCodes() }
                    } label: {
                        Label("提取全部手机验证码", systemImage: "message.badge.fill")
                    }
                    .disabled(store.profiles.isEmpty)
                    HStack(spacing: 4) {
                        Text("已取到").font(.caption).foregroundStyle(.secondary)
                        Text("邮箱码 \(readyMailCodes)/\(store.profiles.count)")
                            .font(.caption.weight(.semibold)).foregroundStyle(.green)
                        Text("·").foregroundStyle(.secondary)
                        Text("手机码 \(readyPhoneCodes)/\(store.profiles.count)")
                            .font(.caption.weight(.semibold)).foregroundStyle(.green)
                        Spacer()
                    }
                } header: {
                    Text("批量取码")
                }

                Section {
                    Button { showingSettings = true } label: {
                        Label("设置 / 运行日志 / HTTPS 通道开关", systemImage: "gearshape")
                    }
                } header: {
                    Text("工具")
                }

                Section {
                    ForEach(store.profiles) { profile in
                        ProfileCard(profile: profile)
                    }
                } header: {
                    Text("注册资料（\(store.profiles.count) 个店铺）")
                } footer: {
                    if store.profiles.isEmpty {
                        Text("还没有资料。点最上方「选择资料文件」导入邮箱账号、接码链接和邮编库。")
                    }
                }
            }
            .listStyle(.insetGrouped)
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
        }
    }
}

// MARK: - 状态行

private struct StatusRow: View {
    let title: String
    let icon: String
    let count: Int

    var body: some View {
        HStack {
            Label(title, systemImage: icon).font(.caption)
            Spacer()
            Text("\(count)").font(.caption.weight(.semibold))
                .foregroundStyle(count > 0 ? .green : .secondary)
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(value.isEmpty)
    }
}

// MARK: - 验证码单元：数字点一下就复制，右侧按钮单独提取

private struct CodeBox: View {
    let title: String
    let code: String
    let loading: Bool
    let onFetch: () async -> Void
    @State private var flashed = false

    private var isReal: Bool {
        !code.isEmpty && !["失败", "暂无短信", "无链接"].contains(code)
    }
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

// MARK: - 一个店铺的资料卡片

private struct ProfileCard: View {
    @EnvironmentObject var store: AppStore
    let profile: RegistrationProfile

    private func isReal(_ code: String) -> Bool {
        !code.isEmpty && !["失败", "暂无短信", "无链接"].contains(code)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("#\(profile.index)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(profile.name.isEmpty ? "—" : profile.name)
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                if isReal(profile.mailCode) {
                    Image(systemName: "envelope.badge.fill")
                        .imageScale(.small).foregroundStyle(.green)
                }
                if isReal(profile.phoneCode) {
                    Image(systemName: "message.badge.fill")
                        .imageScale(.small).foregroundStyle(.green)
                }
            }
            Divider()
            CopyRow(label: "店铺名", value: profile.storeName)
            CopyRow(label: "邮箱", value: profile.email, mono: true)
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
        }
        .padding(.vertical, 6)
    }
}
