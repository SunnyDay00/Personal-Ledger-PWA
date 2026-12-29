import SwiftUI
import UniformTypeIdentifiers

struct SettingsView:View {
    @EnvironmentObject var s:Store
    @State private var budget = false
    @State private var reset = false
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { AccountView() } label: {
                        HStack(spacing:14) {
                            Image(systemName:"person.crop.circle.fill").font(.largeTitle).foregroundStyle(.tint)
                            VStack(alignment:.leading) {
                                Text(s.device.owner?.username ?? "本机账本").font(.headline)
                                Text(s.device.autoSync ? "自动同步中" : "管理账号与云同步").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("记账") {
                    NavigationLink { BooksView() } label: { Label("账本管理",systemImage:"books.vertical") }
                    NavigationLink { CategoriesView() } label: { Label("分类与分组",systemImage:"square.grid.2x2") }
                    Button { budget = true } label: { Label("预算目标",systemImage:"target") }
                    if !s.book.trading { NavigationLink { RulesView() } label: { Label("自动记账",systemImage:"calendar.badge.clock") } }
                    NavigationLink { ShortcutsView() } label: { Label("主屏幕快捷记账",systemImage:"app.badge") }
                    NavigationLink { Appearance() } label: { Label("外观与反馈",systemImage:"paintpalette") }
                }
                Section("数据与隐私") {
                    let days = s.settings.backupReminderDays ?? 7
                    let last = s.settings.lastBackupTime ?? s.data.books.first?.createdAt ?? nowMS()
                    if days > 0 && days <= 365 && nowMS() - last > Stamp(days) * 86_400_000 {
                        Label("超过 \(days) 天未备份，请及时导出账本",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    NavigationLink { DataView() } label: { Label("导入、导出与 WebDAV",systemImage:"externaldrive") }
                    NavigationLink { AISettings() } label: { Label("助手设置",systemImage:"sparkles") }
                    NavigationLink {
                        List(s.device.logs) { event in
                            VStack(alignment:.leading) {
                                Text(event.label)
                                Text(Date(ms:event.timestamp).formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }.navigationTitle("操作与同步日志")
                    } label: { Label("操作与同步日志",systemImage:"clock.arrow.circlepath") }
                    if s.device.owner == nil {
                        Button("清空本机账本",role:.destructive) { reset = true }
                    }
                }
                Section { LabeledContent("原生版本",value:"8.0.0 (25)") }
            }.navigationTitle("设置")
                .sheet(isPresented:$budget) { BudgetView().ledgerAlert(s) }
                .confirmationDialog("清空本机原生版的全部数据？此操作不可撤销。",isPresented:$reset,titleVisibility:.visible) {
                    Button("确认清空",role:.destructive) { s.perform { try await s.logout() } }
                }
        }
    }
}
struct Appearance:View {
    @EnvironmentObject var s:Store
    var body:some View {
        Form {
            Picker("显示",selection:s.pref(\.themeMode,"auto")) { Text("跟随系统").tag("auto");Text("浅色").tag("light");Text("深色").tag("dark") }
            Picker("对比度",selection:s.pref(\.fontContrast,"normal")) { Text("标准").tag("normal");Text("高").tag("high") }
            Section("强调色") {
                Colors(selected:s.pref(\.customThemeColor,s.book.themeColor))
                Button("使用账本颜色") { s.edit("恢复账本颜色") { $0.settings.customThemeColor = nil } }
            }
            Section("录入") {
                Stepper("每行 \(s.settings.categoryRows ?? 5) 个分类",value:s.pref(\.categoryRows,5),in:4...6)
                Stepper("键盘行高 \(s.settings.keypadHeight ?? 40)",value:s.pref(\.keypadHeight,40),in:38...60,step:2)
                Toggle("动画",isOn:s.pref(\.enableAnimations,true))
                Toggle("记账音效",isOn:s.pref(\.enableSound,true))
                Toggle("触感反馈",isOn:s.pref(\.enableHaptics,true))
                Stepper("触感强度 \(s.settings.hapticStrength ?? 2)",value:s.pref(\.hapticStrength,2),in:0...3)
            }
        }.navigationTitle("外观与反馈")
    }
}
struct AccountView:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var invite = ""
    @State private var register = false
    @State private var confirm = false
    @State private var upload = false
    @State private var confirmLogin = false
    var body:some View {
        Form {
            if let session = s.secrets.session, !s.locked {
                Section("当前账号") {
                    Text(session.user.username)
                    Picker("自动退出",selection:Binding(get:{ session.logoutAfter ?? "permanent" },set:{ value in
                        s.perform {
                            let updated = try await Network.policy(session,value:value)
                            var credentials = s.secrets
                            credentials.session = updated
                            try s.configure(credentials)
                        }
                    })) {
                        Text("一周").tag("week");Text("一个月").tag("month");Text("一年").tag("year");Text("长期").tag("permanent")
                    }
                    if let stamp = s.device.lastSync { LabeledContent("上次同步",value:Date(ms:stamp).formatted()) }
                    Button("仅拉取云端更新") { s.perform { try await s.sync(upload:false) } }
                    Button("立即双向同步") { upload = true }
                    Toggle("自动双向同步",isOn:Binding(get:{s.device.autoSync},set:{ enable in
                        do { try s.update("修改同步设置") { $0.autoSync = enable }; if enable { s.queueSync() } }
                        catch { s.error = error.localizedDescription }
                    }))
                    if s.device.autoSync {
                        Stepper("延迟 \(s.settings.syncDebounceSeconds ?? 3) 秒上传",value:s.pref(\.syncDebounceSeconds,3),in:1...60)
                        Stepper("前台每 \(s.settings.versionCheckIntervalFg ?? 60) 秒同步",value:s.pref(\.versionCheckIntervalFg,60),in:15...600,step:15)
                    }
                }
                Section {
                    Button("退出并清除本机数据",role:.destructive) { confirm = true }
                } footer: { Text("双向同步会把本机账本、交易、附件和偏好更新到当前账号。旧版和新版共用同一云端，请先备份。") }
            } else {
                Section {
                    if s.locked { Text("登录已失效，请用 \(s.device.owner?.username ?? "原账号") 重新登录。") }
                    else { Picker("账号",selection:$register) { Text("登录").tag(false); Text("注册").tag(true) }.pickerStyle(.segmented) }
                    TextField("用户名",text:$name).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("密码",text:$password).textContentType(register ? .newPassword : .password)
                    if register { TextField("邀请码",text:$invite).textInputAutocapitalization(.never) }
                    Button(register ? "注册" : "登录") {
                        if !s.data.books.isEmpty && !s.locked { confirmLogin = true } else { signIn() }
                    }.disabled(name.trimmed.isEmpty || password.isEmpty || (register && invite.isEmpty))
                } footer: { Text("使用原有的 sync.sssr.edu.kg 账号体系。首次登录只拉取，不上传账目。") }
                if s.locked { Button("清空本机并切换账号",role:.destructive) { confirm = true } }
            }
            if s.busy { ProgressView() }
        }.navigationTitle("账号与同步").disabled(s.busy)
            .onAppear { name = s.device.owner?.username ?? "" }
            .confirmationDialog("将本机账目与该账号合并？同一条记录按更新时间保留较新版本。",isPresented:$confirmLogin,titleVisibility:.visible) { Button("登录并合并") { signIn() } }
            .confirmationDialog("将本机更改写入云端？",isPresented:$upload,titleVisibility:.visible) { Button("双向同步") { s.perform { try await s.sync(upload:true) } } }
            .confirmationDialog("未同步的本机数据会永久丢失，云端数据保留。请先备份。",isPresented:$confirm,titleVisibility:.visible) {
                Button("确认退出并清除",role:.destructive) { s.perform { try await s.logout() } }
            }
    }
    func signIn() {
        s.perform {
            let session = try await Network.login(name:name,password:password,invite:register ? invite : nil)
            try await s.signIn(session)
            password = ""
            dismiss()
        }
    }
}

struct BackupDocument:FileDocument {
    static var readableContentTypes:[UTType] { [.json,.commaSeparatedText] }
    var bytes:Data
    init(_ bytes:Data) { self.bytes = bytes }
    init(configuration:ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:bytes) }
}
struct DataView:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    @State private var url = ""
    @State private var user = ""
    @State private var password = ""
    @State private var picking = false
    @State private var exporting = false
    @State private var csv = false
    @State private var document = BackupDocument(Data())
    @State private var incoming:Snapshot?
    @State private var overwrite = false
    @State private var ranged = false
    @State private var from = Period.year.bounds(Date()).start
    @State private var to = Date()
    @State private var message = ""
    var body:some View {
        Form {
            if s.busy { ProgressView() }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            Section {
                if !s.data.books.isEmpty {
                    Button("导出完整 JSON（含本机照片）") { export(false) }
                    Toggle("限定 CSV 日期",isOn:$ranged)
                    if ranged {
                        DatePicker("从",selection:$from,displayedComponents:.date)
                        DatePicker("到",selection:$to,displayedComponents:.date)
                    }
                    Button("导出当前账本 CSV") { export(true) }
                }
                Button("导入 JSON 或 CSV") { picking = true }
            } footer: { Text("JSON 不含登录凭据、AI 会话和密钥。CSV 仅含附件编号，导入到当前账本。导出文件含敏感财务数据，请妥善保管。") }
            Section("WebDAV") {
                TextField("https://…/文件夹/",text:$url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户名",text:$user).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("应用密码",text:$password)
                Button("保存连接") { do { try configure(); message = "已保存到钥匙串" } catch { s.error = error.localizedDescription } }
                if !s.data.books.isEmpty { Button("备份至 WebDAV") { overwrite = true } }
                Button("从原生版备份恢复") { pull(false) }
                Button("读取旧版 WebDAV 目录") { pull(true) }
            }
            Section {
                Toggle("前台定期备份",isOn:Binding(get:{s.device.davAuto},set:{ enable in
                    do { if enable { try configure() }; try s.update("备份策略") { $0.davAuto = enable } }
                    catch { s.error = error.localizedDescription }
                }))
                Stepper("间隔 \(s.settings.backupIntervalDays ?? 7) 天",value:s.pref(\.backupIntervalDays,7),in:1...60)
                Stepper("备份提醒 \(s.settings.backupReminderDays ?? 7) 天",value:s.pref(\.backupReminderDays,7),in:0...60)
                if let stamp = s.settings.lastBackupTime { Text("最近备份 " + Date(ms:stamp).formatted()) }
            } footer: { Text("定期备份仅在 App 位于前台时执行。新备份写入 personal-ledger-native.json，保留旧版分年 CSV。") }
        }
        .disabled(s.busy)
        .navigationTitle("备份与迁移")
        .onAppear { url = s.secrets.webdavUrl; user = s.secrets.webdavUser; password = s.secrets.webdavPass }
        .fileExporter(isPresented:$exporting,document:document,contentType:csv ? .commaSeparatedText : .json,defaultFilename:"个人记账本-\(nowMS())") { result in
            switch result {
            case .success:
                message = "已导出"
                s.edit("导出数据",undo:false,sync:false) { if !csv { $0.settings.lastBackupTime = nowMS() } }
            case .failure(let failure): s.error = failure.localizedDescription
            }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.json,.commaSeparatedText,.plainText]) { result in
            do {
                let file = try result.get()
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf:file)
                csv = file.pathExtension.lowercased() != "json"
                incoming = try csv ? Exchange.importCSV(bytes,into:s.data) : Exchange.read(bytes)
            } catch { s.error = error.localizedDescription }
        }
        .confirmationDialog("会替换已有的原生 JSON 备份，是否继续？",isPresented:$overwrite,titleVisibility:.visible) {
            Button("备份") { s.perform { try configure(); try await s.davBackup(); message = "WebDAV 备份完成" } }
        }
        .confirmationDialog("合并备份？",isPresented:Binding(get:{incoming != nil},set:{if !$0 { incoming = nil }}),titleVisibility:.visible,presenting:incoming) { value in
            Button("确认合并") {
                do { try s.restore(value,csv:csv); message = "已合并，自动同步已关闭"; dismiss() }
                catch { s.error = error.localizedDescription }
            }
        } message: { value in
            Text("\(value.books.count) 个账本，\(value.transactions.live.count) 笔有效记录。JSON 按编号保留更新时间较新的版本，CSV 跳过已存在的编号。")
        }
    }
    func configure() throws {
        guard let endpoint = URL(string:url.trimmed),endpoint.scheme == "https",endpoint.host != nil else { throw LedgerError("请输入有效的 HTTPS 地址") }
        var credentials = s.secrets
        credentials.webdavUrl = url.trimmed
        credentials.webdavUser = user
        credentials.webdavPass = password
        try s.configure(credentials)
    }
    func pull(_ legacy:Bool) {
        s.perform { try configure(); csv = false; incoming = try await WebDAV(credentials:s.secrets).restore(legacy:legacy) }
    }
    func export(_ asCSV:Bool) {
        s.perform {
            csv = asCSV
            if asCSV {
                let start = Period.calendar.startOfDay(for:from)
                let end = Period.calendar.date(byAdding:.day,value:1,to:Period.calendar.startOfDay(for:to)) ?? to
                let rows = s.data.items.filter { !ranged || ($0.time >= start && $0.time < end) }
                document = BackupDocument(try Exchange.csv(s.data,entries:rows))
            } else {
                let copy = try await s.backup()
                document = BackupDocument(try JSONEncoder().encode(copy))
            }
            exporting = true
        }
    }
}
