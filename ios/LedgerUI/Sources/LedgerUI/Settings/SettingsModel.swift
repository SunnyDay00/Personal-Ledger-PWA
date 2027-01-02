import Foundation
import LedgerCore
import Network
import Observation

public enum SettingsDestination: String, Hashable, Sendable {
    case security, ai, ledgers, defaultLedger, categories, autoRecords, storage, history, theme, shortcuts, layout
    case export, debug, about
}

struct SyncRetry {
    private(set) var after: Date?
    private var nextDelay: TimeInterval = 3

    mutating func failed(status: Int?, now: Date) {
        let delay = status == 429 ? 60 : nextDelay
        after = now.addingTimeInterval(delay)
        nextDelay = min(60, delay * 2)
    }

    func ready(at now: Date) -> Bool { after.map { $0 <= now } ?? true }
}

struct BackupSchedule {
    private var last: Int64?
    private var interval = 0
    private(set) var due: Date?
    private(set) var reminded = false

    mutating func update(_ preferences: AccountPreferences, now: Date) -> Bool {
        let days = preferences.automatic ? preferences.interval : 0
        if interval != days || last != preferences.lastBackup {
            interval = days
            last = preferences.lastBackup
            due = nil
            if days > 0 {
                if let last, last > 0 {
                    due = max(now.addingTimeInterval(60), Date(ms: last).addingTimeInterval(Double(days) * 86400))
                } else {
                    due = now.addingTimeInterval(300)
                }
            }
        }
        if !reminded, let last, last > 0, preferences.reminder > 0,
            now.timeIntervalSince(Date(ms: last)) > Double(preferences.reminder) * 86400
        {
            reminded = true
            return true
        }
        return false
    }
    mutating func advance(_ now: Date) { due = now.addingTimeInterval(Double(interval) * 86400) }
}

@MainActor @Observable final class SettingsModel {
    enum Job: Equatable {
        case login
        case period(SessionPeriod)
        case logout, testAccount, sync, timing
        case export(JSONExportMode, SettingsScope)
        case debug(Bool)
        case testDAV, saveDAV
        case backup(BackupAction)
    }
    enum Confirmation: Identifiable {
        case logout
        case reset(SettingsScope)
        case fullExport(SettingsScope)
        case refreshDebug
        case period(SessionPeriod)
        case backup(BackupAction)
        var id: String { title }
        var title: String {
            switch self {
            case .logout: "退出后将清空本机账本、流水、图片缓存、AI 对话及所有设置，回到首次使用状态。云端数据保留，未同步数据会丢失。确认退出？"
            case .reset: "确认要退出并清空本地数据吗？"
            case .fullExport: "确认完整导出？"
            case .refreshDebug: "开启调试模式需要刷新页面生效。立即刷新？"
            case .period: "到期自动退出。若有待同步数据，本机账本会锁定，需原账号重新登录。没有待同步数据时将清空本机数据，云端数据保留。确认设置？"
            case .backup(let action): action == .restore ? "确认从云端恢复？" : "确定将本地数据上传备份到云端？"
            }
        }
        var message: String? {
            switch self {
            case .reset:
                "这将清空原生版的账本、分类、流水、图片、AI 对话和所有设置，移除云同步和 WebDAV 配置，恢复为首次启动状态。云端数据保留，未同步数据会丢失。升级时保留的旧版副本不会删除或重新导入。"
            case .fullExport: "文件未加密，可能包含登录令牌、WebDAV 账号和密码、AI 密钥及其他访问凭据。请仅保存到自己信任的位置。"
            case .backup: "会先下载并按更新时间合并，再写回有变化的文件。备份配置可能包含 WebDAV 密码和 AI 密钥。"
            default: nil
            }
        }
        var destructive: Bool {
            switch self {
            case .logout, .reset, .period, .fullExport: true
            default: false
            }
        }
    }

    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private let database: LedgerDatabase
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var runningJob: Task<Void, Never>?
    @ObservationIgnored private var queuedChanges: Fields = [:]
    private(set) var pendingAppearance: Fields = [:]
    @ObservationIgnored private var schedule = BackupSchedule()
    @ObservationIgnored private var lastRevision: Int64?
    @ObservationIgnored private var sendAt: Date?
    @ObservationIgnored private var firstPendingAt: Date?
    @ObservationIgnored private var retry = SyncRetry()
    @ObservationIgnored private var checkAt = Date.distantPast
    @ObservationIgnored private var validationNeeded = true
    @ObservationIgnored private var nextAutomaticCheck = Date.distantPast
    @ObservationIgnored private var lastAutomaticGeneration: UUID?
    @ObservationIgnored private var runningAutomatic = false
    @ObservationIgnored private var cacheCleanupAt: Date?
    private var validating = false
    var active = true {
        didSet {
            checkAt = .distantPast
            if active {
                validationNeeded = true
                nextAutomaticCheck = .distantPast
            }
        }
    }
    private(set) var destination: SettingsDestination?
    private(set) var assistantEditor: AssistantSettingsModel?
    private(set) var bookSettings: BookSettingsModel?
    private(set) var categorySettings: CategorySettingsModel?
    private(set) var autoRecords: AutoRecordModel?
    private(set) var shortcuts: ShortcutModel?
    private(set) var imageCache: ImageCacheModel?
    private(set) var job: Job?
    private(set) var original: DAVForm?
    private var savedTiming = SyncTiming()
    var timing = SyncTiming()
    var dav = DAVForm()
    var login = LoginForm()
    var confirmation: Confirmation?
    var exportOptions: SettingsScope?
    var jsonShare: LedgerShareFile?
    let diagnostics = DeviceDiagnostics()
    var loginError: String?
    var dirty: Bool { original != nil && dav != original }
    var busy: Bool { job != nil || validating }

    init(home: LedgerHomeModel, database: LedgerDatabase) {
        self.home = home
        self.database = database
    }

    func reset() {
        navigate(nil)
        diagnostics.stop()
        writing?.cancel()
        writing = nil
        queuedChanges = [:]
        pendingAppearance = [:]
        schedule = BackupSchedule()
        lastAutomaticGeneration = nil
        nextAutomaticCheck = .distantPast
        cacheCleanupAt = nil
        lastRevision = nil
        sendAt = nil
        firstPendingAt = nil
        checkAt = .distantPast
        retry = SyncRetry()
        validationNeeded = true
    }
    func navigate(_ page: SettingsDestination?) {
        if page == .export {
            guard !busy, home?.saving == false, destination == nil else { return }
            exportOptions = home?.input?.settingsScope
            return
        }
        if page == .debug {
            if home?.settings["debugMode"]?.flag == true { diagnostics.start() }
            return
        }
        generation = UUID()
        exportOptions = nil
        jsonShare = nil
        assistantEditor?.close()
        assistantEditor = nil
        bookSettings?.close()
        bookSettings = nil
        categorySettings?.close()
        categorySettings = nil
        autoRecords?.close()
        autoRecords = nil
        shortcuts?.close()
        shortcuts = nil
        imageCache?.close()
        imageCache = nil
        if page == .storage, let home { imageCache = ImageCacheModel(home: home, database: database) }
        if page == .autoRecords, let home { autoRecords = AutoRecordModel(home: home) }
        if page == .shortcuts, let home { shortcuts = ShortcutModel(home: home) }
        if page == .categories, let home {
            categorySettings = CategorySettingsModel(home: home, database: database)
        }
        if page == .ledgers, let home {
            bookSettings = BookSettingsModel(home: home, database: database)
        }
        if page == .ai, let home {
            assistantEditor = AssistantSettingsModel(home: home, database: database)
        }
        destination = page
        confirmation = nil
        login = LoginForm()
        loginError = nil
        original = nil
        dav = DAVForm()
        timing = home?.input?.account?.timing ?? SyncTiming()
        savedTiming = timing
    }
    func drafts(reload: Bool = false) async {
        guard destination == .security else { return }
        let current = generation
        do {
            let fresh = try await database.backupForm()
            guard current == generation else { return }
            if !dirty || reload {
                dav = fresh
                original = fresh
            }
            if timing == savedTiming || reload {
                timing = home?.input?.account?.timing ?? SyncTiming()
                savedTiming = timing
            }
        } catch { home?.errorMessage = "无法读取本机配置" }
    }
    func logs() async throws -> [Fields] { try await database.syncLogs() }
    func operationHistory() async throws -> [LedgerOperation] {
        guard destination == .history else { throw CancellationError() }
        let current = generation
        let items = try await database.operationHistory()
        guard current == generation else { throw CancellationError() }
        return items
    }

    func changeAppearance(_ change: LedgerAppearance.Change) {
        guard let home, home.input != nil else { return }
        let changes = home.appearance.patch(change)
        guard !changes.isEmpty else { return }
        pendingAppearance.merge(changes) { _, latest in latest }
        update(changes)
        switch change {
        case .sound(true): home.play(.click)
        case .haptics(true): HomeFeedback.vibrate(.medium, settings: home.settings)
        case .strength(let value):
            HomeFeedback.vibrate(value == 1 ? .light : value == 2 ? .medium : .heavy, settings: home.settings)
        default: break
        }
    }

    // Keep the latest value for each field while a previous local write is in flight.
    // The queue belongs to the session, so leaving a subpage does not discard a slider change.
    func update(_ changes: Fields) {
        guard !changes.isEmpty else { return }
        queuedChanges.merge(changes) { _, latest in latest }
        guard writing == nil else { return }
        writing = Task { [weak self] in
            guard let self, let home = self.home else { return }
            while !self.queuedChanges.isEmpty {
                guard !Task.isCancelled else { return }
                let patch = self.queuedChanges
                self.queuedChanges = [:]
                do {
                    try await self.database.apply(
                        [LocalEdit(.settings, id: "main", changes: patch)], at: Date.now.ms)
                } catch {
                    guard !Task.isCancelled else { return }
                    home.errorMessage = "保存设置失败"
                }
                guard !Task.isCancelled else { return }
                if self.queuedChanges.isEmpty { await home.refresh() }
            }
            guard !Task.isCancelled else { return }
            self.pendingAppearance = [:]
            self.writing = nil
        }
    }

    func finishSettingsWrites() async {
        await writing?.value
    }

    func finishJob() async { await runningJob?.value }

    private func save(_ draft: DAVForm, previous: DAVForm?) async throws {
        guard let previous else { throw LedgerFailure.sourceChanged }
        if previous != draft { try await database.saveBackupForm(draft, replacing: previous) }
    }
    func requestReset() {
        guard !busy, let home, !home.saving, let scope = home.input?.settingsScope else { return }
        confirmation = .reset(scope)
    }

    func confirm(_ request: Confirmation) {
        guard !busy, let home, home.tab == .settings else { return }
        confirmation = nil
        switch request {
        case .reset(let scope):
            guard destination == nil, scope == home.input?.settingsScope, !home.saving else { return }
            start(.logout)
        case .fullExport(let scope): start(.export(.complete, scope))
        case .refreshDebug:
            guard home.settings["debugMode"]?.flag == true else { return }
            diagnostics.start()
            Task { await home.refresh() }
        case .logout: start(.logout)
        case .period(let period): start(.period(period))
        case .backup(let action): start(.backup(action))
        }
    }

    func start(_ action: Job) {
        guard !busy, let home else { return }
        let scope = home.input?.settingsScope
        job = action
        let form = login
        let backup = dav
        let previous = original
        let sync = timing
        let current = generation
        loginError = nil
        runningJob = Task {
            defer {
                runningJob = nil
                job = nil
                home.syncStatus.syncing = false
            }
            var message: String?
            var reload = false
            do {
                switch action {
                case .logout:
                    await finishSettingsWrites()
                    guard let scope, current == generation else { return }
                    try await database.logoutAndReset(matching: scope)
                    home.clearSession()
                case .export(let mode, let expected):
                    await finishSettingsWrites()
                    guard current == generation, home.tab == .settings, destination == nil,
                        let input = home.input, let ledgerID = home.currentLedgerID,
                        expected == input.settingsScope
                    else { return }
                    let context = JSONExportContext(
                        scope: expected, ledgerID: ledgerID, order: input.books.map(\.recordID),
                        date: home.date.ms,
                        period: home.period, online: home.syncStatus.online, syncing: home.syncStatus.syncing,
                        lastError: home.syncStatus.error)
                    let file = try await database.exportJSON(context, mode: mode, at: Date.now.ms)
                    let prepared = try await LedgerShareFile.prepare(file)
                    let latest = try await database.settingsScope()
                    guard current == generation, home.tab == .settings, expected == home.input?.settingsScope,
                        latest == expected
                    else { return }
                    jsonShare = prepared
                    return
                case .debug(let enabled):
                    guard let scope else { return }
                    try await database.setDebugMode(enabled, matching: scope)
                    if !enabled { diagnostics.stop() }
                    await home.refresh()
                    if enabled, current == generation, home.settings["debugMode"]?.flag == true {
                        confirmation = .refreshDebug
                    }
                    return
                case .login:
                    home.syncStatus.syncing = true
                    try await database.signIn(form)
                    home.syncStatus.error = nil
                    validationNeeded = false
                    reload = true
                case .period(let period): try await database.setLogoutPeriod(period)
                case .testAccount:
                    _ = try await database.testAccount()
                    message = "连接成功"
                case .sync:
                    home.syncStatus.syncing = true
                    await finishSettingsWrites()
                    try await database.syncAccount(manual: true)
                    retry = SyncRetry()
                    sendAt = nil
                    firstPendingAt = nil
                    home.syncStatus.error = nil
                    let pending = try await database.rows(.syncQueue).count
                    message = pending == 0 ? "同步成功" : "本次同步完成，另有 \(pending) 项新修改待同步"
                case .timing:
                    try await database.saveSyncTiming(sync)
                    savedTiming = sync
                    message = "设置已保存"
                    checkAt = .distantPast
                case .testDAV:
                    try await database.testBackup(backup)
                    message = "连接成功"
                case .saveDAV:
                    try await save(backup, previous: previous)
                    if current == generation { original = backup }
                    message = "配置已保存"
                case .backup(let operation):
                    home.syncStatus.syncing = true
                    try await save(backup, previous: previous)
                    if current == generation { original = backup }
                    try await database.backup(operation)
                    message = operation == .restore ? "恢复成功" : "备份成功"
                }
            } catch {
                message = (error as? TransferFailure)?.message ?? "操作失败，请检查网络及配置后重试"
                if case .export = action { message = "导出失败，请检查本机存储空间和登录状态后重试。" }
                if case .debug = action { message = "保存调试模式失败，请重试。" }
                if action == .logout { message = "退出时清理本地数据失败，请重新打开应用后重试。" }
                if action == .sync { home.syncStatus.error = message }
                if (error as? TransferFailure)?.status == 401 && (action == .testAccount || action == .sync) {
                    validationNeeded = true
                    checkAt = .distantPast
                }
            }
            await home.refresh()
            guard current == generation else { return }
            if action == .login {
                if home.input?.loggedIn == true {
                    login = LoginForm()
                } else {
                    loginError = message
                    message = nil
                }
            }
            await drafts(reload: reload)
            if let message { home.errorMessage = message }
        }
    }

    func monitor() async {
        guard home?.syncStatus.online == true else { return }
        let monitor = NWPathMonitor()
        let stream = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "ledger.sync.network"))
        defer { monitor.cancel() }
        for await online in stream {
            let restored = online && home?.syncStatus.online == false
            home?.syncStatus.online = online
            if restored { retry = SyncRetry() }
            if online {
                validationNeeded = true
                checkAt = .distantPast
            }
        }
    }

    /// Tasks live only as long as the mounted native shell. iOS may suspend
    /// timers in the background. The next foreground tick rechecks deadlines.
    func run() async {
        while !Task.isCancelled {
            await tick(now: .now)
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    /// Rules run locally even when offline. The shell checks again on resume or a catalog change.
    private func runAutomaticIfNeeded(_ home: LedgerHomeModel, now: Date) async -> Bool {
        guard active, !runningAutomatic, let input = home.input, input.activeCount > 0,
            now >= nextAutomaticCheck || lastAutomaticGeneration != input.generation
        else { return false }
        runningAutomatic = true
        defer { runningAutomatic = false }
        lastAutomaticGeneration = input.generation
        nextAutomaticCheck = now.addingTimeInterval(60)
        do {
            let run = try await database.runAutoRecords(at: now.ms)
            guard run.advanced > 0 else { return false }
            await home.refresh()
            return true
        } catch LedgerFailure.busy {
            nextAutomaticCheck = now.addingTimeInterval(1)
        } catch is CancellationError {
            return true
        } catch {
            if home.errorMessage == nil { home.errorMessage = "自动记录保存失败，将在下次检查时重试。" }
        }
        return false
    }

    // A single delayed cleanup per activated session, including offline use.
    // Reopening settings and changing the limit do not restart this timer.
    private func maintainImageCache(now: Date) async {
        guard active else { return }
        guard let deadline = cacheCleanupAt else {
            cacheCleanupAt = now.addingTimeInterval(10)
            return
        }
        guard deadline <= now, imageCache?.saving != true else { return }
        cacheCleanupAt = .distantFuture
        do {
            try await database.enforceImageCacheLimit()
            await imageCache?.load()
        } catch LedgerFailure.busy {
            cacheCleanupAt = now.addingTimeInterval(1)
        } catch is CancellationError {
            cacheCleanupAt = nil
        } catch {
            // A failed startup cleanup must not interrupt normal ledger use.
        }
    }

    func tick(now: Date) async {
        guard !busy, let home, let account = home.input?.account, !account.needsSetup, !home.saving else { return }
        let online = home.syncStatus.online
        if schedule.update(account, now: now) {
            home.errorMessage = "建议手动备份：距离上次备份已超过 \(account.reminder) 天"
        }
        let expired = account.expiry.map { $0 <= now.ms } ?? false
        if account.username != nil && (expired || (online && validationNeeded && now >= checkAt)) {
            validating = true
            defer { validating = false }
            do {
                await finishSettingsWrites()
                try await database.validateSession(online: online)
                let latest = try await database.accountPreferences()
                if latest.needsSetup { home.clearSession() } else { validationNeeded = false }
                if account != latest { await home.refresh() }
            } catch LedgerFailure.reauthenticationRequired {
                await home.refresh()
            } catch {
                checkAt = now.addingTimeInterval(10)
            }
            return
        }
        if account.username == nil || !online || !validationNeeded {
            await maintainImageCache(now: now)
            if await runAutomaticIfNeeded(home, now: now) { return }
        }
        guard online else { return }
        if let next = schedule.due, next <= now {
            schedule.advance(now)
            validating = true
            home.syncStatus.syncing = true
            defer {
                validating = false
                home.syncStatus.syncing = false
            }
            try? await database.backup(.automatic)
            await home.refresh()
            await drafts()
            return
        }
        guard account.username != nil, !validationNeeded, retry.ready(at: now) else { return }
        let revision = home.input?.pendingRevision
        if revision != lastRevision {
            lastRevision = revision
            if revision == nil {
                sendAt = nil
                firstPendingAt = nil
            } else {
                let delay = Double(max(1, account.timing.delay))
                let first = firstPendingAt ?? now
                firstPendingAt = first
                // Continued typing must not postpone an entire outbox indefinitely.
                sendAt = min(now.addingTimeInterval(delay), first.addingTimeInterval(max(30, delay)))
            }
        }
        let ready = sendAt.map { $0 <= now } ?? false
        guard ready || retry.after != nil || (now >= checkAt && sendAt == nil) else { return }
        sendAt = nil
        firstPendingAt = nil
        let interval = active ? account.timing.foreground : account.timing.background
        checkAt = now.addingTimeInterval(Double(max(2, interval)))
        validating = true
        defer {
            validating = false
            home.syncStatus.syncing = false
        }
        do {
            let uploading = ready || (home.input?.queued ?? 0) > 0
            home.syncStatus.syncing = uploading
            let changed = try await database.syncAccount(manual: false, checkVersion: !uploading)
            retry = SyncRetry()
            home.syncStatus.error = nil
            if changed {
                await home.refresh()
                await drafts()
            }
        } catch {
            guard !Task.isCancelled else { return }
            let status = (error as? TransferFailure)?.status
            if status == 401 {
                validationNeeded = true
                checkAt = .distantPast
            } else {
                retry.failed(status: status, now: .now)
            }
            home.syncStatus.error = (error as? TransferFailure)?.message ?? "请检查网络后重试"
            if !Task.isCancelled { await home.refresh() }
        }
    }
}
