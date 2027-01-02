import LedgerCore
import SwiftUI

struct SecurityView: View {
    let model: LedgerHomeModel
    @Bindable var state: SettingsModel
    private var account: AccountPreferences? { model.input?.account }
    private var accent: Color { Color(uiColor: model.tint) }
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible())]
    private let inset = Color.pair(0xf9fafb, 0x27272a)
    private let corner = RoundedRectangle(cornerRadius: 12)
    private func date(_ time: Int64) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy/MM/dd HH:mm"
        return format.string(from: Date(ms: time))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("账号同步").font(.system(size: 16, weight: .semibold))
                Spacer()
                hint(account?.username == nil ? "本地模式" : "已登录")
            }
            if let account, let name = account.username {
                session(account, name: name)
            } else {
                auth
            }
        }.padding(16).originalCard().disabled(state.job != nil)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("WebDAV 手动备份").font(.system(size: 16, weight: .semibold))
                hint("支持手动备份/恢复，也可开启定期自动备份。")
            }
            HStack {
                Text("上次自动备份").foregroundStyle(Color.secondaryInk)
                Spacer()
                Text(account?.lastAuto.map(date) ?? "暂无").fontWeight(.medium)
            }.font(.system(size: 14)).padding(12).background(inset, in: corner)
            davFields
            HStack(spacing: 12) {
                button("测试连接", .testDAV, "连接中…")
                if state.dirty { button("保存配置", .saveDAV, primary: true) }
            }
            HStack(spacing: 16) {
                transferButton(.manual, "CloudUpload", "立即备份", "本地 → 云端")
                transferButton(.restore, "CloudDownload", "从云端恢复", "云端 → 本地")
            }.padding(.top, 8)
        }.padding(16).originalCard().disabled(state.original == nil || state.job != nil)
            .task { await state.drafts() }
    }

    @ViewBuilder private var auth: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("账号", selection: $state.login.registering) {
                Text("登录").tag(false)
                Text("注册").tag(true)
            }.pickerStyle(.segmented).onChange(of: state.login.registering) { _, _ in state.loginError = nil }
            field("用户名") { TextField("alice", text: $state.login.username).textContentType(.username) }
            field("密码") {
                SecureField("至少 8 位", text: $state.login.password).textContentType(
                    state.login.registering ? .newPassword : .password)
            }
            if state.login.registering {
                field("注册邀请码") { SecureField("由服务端管理员提供", text: $state.login.invite) }
            }
            if let error = state.loginError { Text(error).font(.system(size: 12)).foregroundStyle(Color.negative) }
            button(state.login.registering ? "注册并登录" : "登录", .login, "处理中…", primary: true)
        }
        hint("未登录时应用保持本地模式，账目会继续保存在本机，不会尝试 D1 同步。")
    }

    @ViewBuilder private func session(_ preferences: AccountPreferences, name: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                hint(preferences.expiry.map { "自动退出：" + date($0) } ?? "长期登录")
            }
            Spacer()
            Button("退出登录") { state.confirmation = .logout }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.negative)
                .padding(.horizontal, 12).padding(.vertical, 8).background(Color.negative.opacity(0.1), in: corner)
                .disabled(state.busy)
        }.padding(12).background(inset, in: corner)
        VStack(alignment: .leading, spacing: 6) {
            field("自动退出") {
                Picker(
                    "自动退出",
                    selection: Binding(
                        get: { preferences.period },
                        set: { period in
                            guard period != preferences.period else { return }
                            if period == .permanent {
                                state.start(.period(period))
                            } else {
                                state.confirmation = .period(period)
                            }
                        })
                ) {
                    ForEach(SessionPeriod.allCases, id: \.self) { period in Text(period.label).tag(period) }
                }.labelsHidden().tint(Color.ink).disabled(state.busy)
            }
            hint("从设置成功时开始计时（一周 7 天、一个月 30 天、一年 365 天）。到期时若有待同步数据，账本将锁定保留，需原账号重新登录。否则清空本机数据。后台到期后，下次打开时执行。")
        }
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            number("自动同步延时（秒）", $state.timing.delay)
            number("前台版本探测（秒）", $state.timing.foreground)
            number("后台版本探测（秒）", $state.timing.background)
        }
        LazyVGrid(columns: columns, spacing: 12) {
            button("测试连接", .testAccount, "测试中...")
            SettingsCloudButton(model: model, full: true)
            button("立即同步", .sync, "同步中...")
            button("保存设置", .timing, primary: true)
        }.padding(.top, 8)
    }

    private var davFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("服务器地址 (URL)") {
                TextField("https://dav.example.com/remote.php/webdav", text: $state.dav.url).keyboardType(.URL)
            }
            field("账号 (User)") { TextField("", text: $state.dav.user) }
            field("密码 / 应用密钥") { SecureField("", text: $state.dav.password) }
            number("备份提醒天数（0 表示关闭提醒）", $state.dav.reminder)
            Toggle(isOn: $state.dav.automatic) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("定期自动备份").font(.system(size: 14, weight: .medium))
                    hint("按设定天数自动备份，执行前会先同步 D1+KV。")
                }
            }.padding(12).background(inset, in: corner)
            number("自动备份间隔（天）", $state.dav.interval).disabled(!state.dav.automatic).opacity(
                state.dav.automatic ? 1 : 0.5)
        }
    }

    private func transferButton(_ action: BackupAction, _ icon: String, _ title: String, _ subtitle: String)
        -> some View
    {
        Button {
            guard state.dav.complete else {
                model.errorMessage = action == .restore ? "WebDAV 配置不完整，无法恢复" : "WebDAV 配置不完整，无法备份"
                return
            }
            state.confirmation = .backup(action)
        } label: {
            VStack(spacing: 8) {
                Group {
                    if state.job == .backup(action) { ProgressView() } else { LedgerIcon(icon, 20) }
                }.foregroundStyle(accent).frame(width: 40, height: 40).background(
                    accent.opacity(0.1), in: Circle())
                Text(title).font(.system(size: 14, weight: .medium))
                Text(subtitle).font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
            }.padding(16).frame(maxWidth: .infinity).originalCard()
        }.disabled(state.busy)
    }
    private func hint(_ title: String) -> some View {
        Text(title).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).fixedSize(
            horizontal: false, vertical: true)
    }
    private func button(
        _ label: String, _ action: SettingsModel.Job, _ pending: String = "保存中…", primary: Bool = false
    ) -> some View {
        Button {
            state.start(action)
        } label: {
            Text(state.job == action ? pending : label)
                .font(.system(size: 14, weight: .medium)).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(primary ? Color.white : Color.ink).background(
                    primary ? accent : Color.disc, in: corner)
        }.disabled(state.busy)
    }
    private func number(_ label: String, _ value: Binding<Int>) -> some View {
        field(label) { TextField("", value: value, format: .number.grouping(.never)).keyboardType(.numberPad) }
    }
    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.secondaryInk).padding(
                .leading, 4)
            content().accessibilityLabel(label)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .font(.system(size: 14)).padding(.horizontal, 12).frame(
                    maxWidth: .infinity, minHeight: 44, alignment: .leading
                )
                .background(Color.disc, in: corner)
        }
    }
}
