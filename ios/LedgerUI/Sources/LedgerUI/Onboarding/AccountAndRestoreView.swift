import LedgerCore
import SwiftUI

extension OnboardingView {
    @ViewBuilder var account: some View {
        heading("账号同步", bottom: 8)
        Text("登录后将账本和图片附件同步到你的私有账号。")
            .font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 24)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 0) {
                accountMode("登录", registering: false)
                accountMode("注册", registering: true)
            }.padding(4).background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 12) {
                field("用户名") {
                    TextField("alice", text: $state.form.username).textContentType(.username)
                }
                field("密码") {
                    SecureField("至少 8 位", text: $state.form.password)
                        .textContentType(state.form.registering ? .newPassword : .password)
                }
                if state.form.registering {
                    field("注册邀请码") {
                        SecureField("由服务端管理员提供", text: $state.form.invite)
                    }
                }
                if let message = state.loginError {
                    Text(message).font(.system(size: 12)).foregroundStyle(Color.negative).padding(.horizontal, 4)
                }
                Button {
                    Task { await state.signIn() }
                } label: {
                    HStack(spacing: 8) {
                        if state.busy { ProgressView().controlSize(.small).tint(.white) }
                        Text(state.form.registering ? "注册并登录" : "登录")
                    }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(color: accent.opacity(0.2), radius: 6, y: 5)
                }.opacity(state.busy ? 0.6 : 1).buttonStyle(SetupPressStyle())
            }.onSubmit { Task { await state.signIn() } }
            if state.activity == .migrating {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在迁移本地与旧版云端数据...")
                        .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                }
            }
        }.padding(16).originalCard()
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.secondaryInk)
                .padding(.leading, 4).frame(minHeight: 16)
            content().accessibilityLabel(label).autocorrectionDisabled().textInputAutocapitalization(.never)
                .font(.system(size: 14)).padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func accountMode(_ title: String, registering: Bool) -> some View {
        let selected = state.form.registering == registering
        return Button {
            state.form.registering = registering
            state.loginError = nil
        } label: {
            Text(title).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.ink : Color.secondaryInk)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background {
                    if selected { RoundedRectangle(cornerRadius: 8).fill(Color.active).smallShadow() }
                }.contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder var restore: some View {
        heading("恢复数据")
        VStack(spacing: 24) {
            VStack(spacing: 0) {
                LedgerIcon("FileJson", 48).foregroundStyle(Color.secondaryInk).padding(.bottom, 16)
                Text("选择 .json 备份文件").font(.system(size: 16, weight: .medium))
                    .frame(minHeight: 24).padding(.bottom, 24)
                Button {
                    state.picking = true
                } label: {
                    HStack(spacing: 8) {
                        if state.busy { ProgressView().controlSize(.small).tint(.white) }
                        Text("选择文件").font(.system(size: 16, weight: .medium))
                    }.foregroundStyle(.white).padding(.horizontal, 32).frame(minHeight: 48)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.1), radius: 6, y: 5)
                }.buttonStyle(SetupPressStyle())
            }.frame(maxWidth: .infinity).padding(.vertical, 42)
                .background(Color.card.opacity(0.5), in: card)
                .overlay(
                    card.strokeBorder(
                        Color.pair(0xd1d5db, 0x3f3f46), style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    LedgerIcon("Cloud", 16).foregroundStyle(accent)
                    Text("账号云同步").font(.system(size: 14, weight: .semibold))
                }.frame(minHeight: 20)
                Text("如需恢复账号云端数据，请先登录或注册账号。")
                    .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                Button {
                    state.show(.auth)
                } label: {
                    Text("登录账号").font(.system(size: 16, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(SetupPressStyle())
            }.padding(16).originalCard()
        }
    }
}

struct RestoreOptions: View {
    let state: OnboardingModel
    let backup: FirstRunBackup
    @State private var webDAV = false
    @State private var aiKey = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if backup.hasWebDAV { Toggle("恢复 WebDAV 配置和密码", isOn: $webDAV) }
                    if backup.hasAIKey { Toggle("恢复 AI 密钥", isOn: $aiKey) }
                } header: {
                    Text("可选配置")
                } footer: {
                    Text("默认只恢复账本和非敏感设置。仅从可信文件恢复凭据。账号需要重新登录，自动备份保持关闭，使用 AI 前需重新确认授权。")
                }
            }
            .navigationTitle("恢复数据").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { state.backup = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认恢复") {
                        Task { await state.confirm(backup, webDAV: webDAV, aiKey: aiKey) }
                    }
                }
            }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
