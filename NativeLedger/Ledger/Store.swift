import SwiftUI
import Security
import AudioToolbox

enum Vault {
    static let query: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "com.personal.ledger.pwa") + ".native",
        kSecAttrAccount as String:"credentials"
    ]
    static func read() throws -> Secrets {
        var args = query
        args[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(args as CFDictionary,&result)
        if status == errSecItemNotFound { return Secrets() }
        guard status == errSecSuccess, let data = result as? Data else { throw LedgerError("钥匙串不可用，请解锁后重试") }
        return try JSONDecoder().decode(Secrets.self,from:data)
    }
    static func write(_ value: Secrets) throws {
        let data = try JSONEncoder().encode(value)
        let fields = [kSecValueData as String:data]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var args = query
            args[kSecValueData as String] = data
            args[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(args as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw LedgerError("无法保存钥匙串凭据") }
    }
}

struct Event: Codable, Identifiable {
    var id = uid()
    var timestamp = nowMS()
    var details: String?
    var message: String?
    var type: String?
    var file: String?
    var label: String { details ?? message ?? file ?? type ?? "操作" }
}
struct Chat: Codable, Identifiable {
    var id = uid()
    var title: String
    var defaultLedgerId: String
    var createdAt = nowMS()
    var updatedAt = nowMS()
}
struct Message: Codable, Identifiable {
    var id = uid()
    var conversationId: String
    var role: String
    var content: String
    var createdAt = nowMS()
}
struct DeviceData: Codable {
    var snapshot = Snapshot()
    var owner: User?
    var pending = Set<String>()
    var logs = [Event]()
    var chats = [Chat]()
    var messages = [Message]()
    var autoSync = false
    var lastSync: Stamp?
    var davAuto = false
    var welcomed = false
}
struct LegacyExtras: Decodable {
    struct Config: Decodable {
        struct AI: Decodable { var apiKey: String?; var model: String? }
        var authSession: Session?
        var webdavUrl: String?
        var webdavUser: String?
        var webdavPass: String?
        var aiConfig: AI?
    }
    var settings: Config
    var pending: [String]?
    var operationLogs: [Event]?
    var backupLogs: [Event]?
    var aiConversations: [Chat]?
    var aiMessages: [Message]?
}

@MainActor final class Store: ObservableObject {
    @Published private(set) var device = DeviceData()
    @Published private(set) var secrets = Secrets()
    @Published var error: String?
    @Published var loading = true
    @Published var failed = false
    @Published var busy = false
    @Published var period = Period.month
    @Published var anchor = Date()
    @Published var compose: Entry?
    @Published var notice: String?
    @Published private(set) var undoData: Snapshot?
    var data: Snapshot { device.snapshot }
    var book: Book { data.book }
    var rows: [Entry] { period.rows(data.items,anchor) }
    var settings: Preferences { data.settings }
    var locked: Bool { device.owner != nil && (device.owner?.id != secrets.session?.user.id || secrets.session?.expired != false) }
    private let base = URL.applicationSupportDirectory.appending(path:"NativeLedger",directoryHint:.isDirectory)
    private var location: URL { base.appending(path:"ledger.json") }
    private var syncTask: Task<Void,Never>?
    private var started = false
    private var revision = 0
    private var lastAttempt = Date.distantPast

    func start(retry:Bool = false) async {
        if started && !retry { return }
        started = true
        failed = false
        loading = true
        defer { loading = false }
        do {
            try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:location.path) {
                let restored = try JSONDecoder().decode(DeviceData.self,from:Data(contentsOf:location))
                try Exchange.validate(restored.snapshot)
                device = restored
                secrets = try Vault.read()
                if let preferred = restored.snapshot.settings.defaultLedgerId, restored.snapshot.books.contains(where: { $0.id == preferred }) {
                    device.snapshot.currentLedgerId = preferred
                }
            } else {
                var fresh = DeviceData()
                var credentials = Secrets()
                if let raw = try await LegacyReader().read() {
                    var snapshot = try Exchange.read(raw)
                    let extra = try JSONDecoder().decode(LegacyExtras.self,from:raw)
                    let config = extra.settings
                    credentials.session = config.authSession
                    credentials.webdavUrl = config.webdavUrl ?? ""
                    credentials.webdavUser = config.webdavUser ?? ""
                    credentials.webdavPass = config.webdavPass ?? ""
                    credentials.aiKey = config.aiConfig?.apiKey ?? ""
                    credentials.model = config.aiConfig?.model ?? credentials.model
                    fresh.owner = credentials.session?.user
                    fresh.pending = Set(extra.pending ?? [])
                    fresh.logs = ((extra.operationLogs ?? []) + (extra.backupLogs ?? [])).sorted { $0.timestamp > $1.timestamp }
                    fresh.chats = extra.aiConversations ?? []
                    fresh.messages = extra.aiMessages ?? []
                    try saveMedia(&snapshot)
                    fresh.snapshot = snapshot
                    fresh.welcomed = !snapshot.books.isEmpty
                    notice = "已从旧版读取 \(snapshot.books.count) 个账本、\(snapshot.transactions.live.count) 条账目。请先核对，再启用同步。"
                }
                try Vault.write(credentials)
                secrets = credentials
                try persist(fresh)
            }
            updateShortcuts()
        } catch {
            failed = true
            self.error = "读取账本失败，已保留原数据。\n" + error.localizedDescription
        }
    }

    private func persist(_ value:DeviceData) throws {
        try Exchange.validate(value.snapshot)
        let bytes = try JSONEncoder().encode(value)
        try bytes.write(to:location,options:[.atomic,.completeFileProtection])
        device = value
        revision += 1
        updateShortcuts()
    }
    func configure(_ value:Secrets) throws {
        try Vault.write(value)
        secrets = value
    }
    @discardableResult
    func edit(_ label:String, undo:Bool = true, sync:Bool = true, _ change:(inout Snapshot) throws -> Void) -> Bool {
        do {
            guard !failed, !loading, !locked else { throw LedgerError("请先解锁账本") }
            var next = device
            try change(&next.snapshot)
            next.snapshot.selectValidBook()
            if next.snapshot == data { return true }
            if next.snapshot.settings != settings && sync {
                next.snapshot.settings.settingsUpdatedAt = max(nowMS(),(settings.settingsUpdatedAt ?? 0) + 1)
            }
            if book.trading && next.snapshot.currentLedgerId == book.id && next.snapshot.transactions != data.transactions {
                try next.snapshot.verifyTradeChanges(from:data)
            }
            if !label.isEmpty { next.logs.insert(Event(details:label),at:0) }
            let previous = data
            try persist(next)
            if undo { undoData = previous } else if sync { undoData = nil }
            if sync { queueSync() }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func update(_ label:String, _ change:(inout DeviceData) throws -> Void) throws {
        var next = device
        try change(&next)
        if !label.isEmpty { next.logs.insert(Event(details:label),at:0) }
        let changed = next.snapshot != data
        try persist(next)
        if changed { undoData = nil }
    }
    func pref<T>(_ path: WritableKeyPath<Preferences,T?>, _ fallback:T) -> Binding<T> {
        Binding(get:{ self.settings[keyPath:path] ?? fallback },set:{ value in
            self.edit("",undo:false) { $0.settings[keyPath:path] = value }
        })
    }
    func remember(_ query:String) {
        edit("",undo:false,sync:false) { value in
            let existing = (value.settings.searchHistory ?? []).filter { $0 != query }
            value.settings.searchHistory = query.isEmpty ? [] : Array(([query] + existing).prefix(10))
        }
    }
    func select(_ id:String) {
        edit("",undo:false,sync:false) { $0.currentLedgerId = id }
    }
    func newEntry(_ kind:String = "expense") {
        guard !book.id.isEmpty else { return }
        compose = Entry(ledgerId:book.id,amount:0,type:kind,categoryId:"")
    }
    func save(_ entry: Entry, images:[String:Data]) throws {
        guard entry.ledgerId == book.id, !locked else { throw LedgerError("账本已切换，请重新录入") }
        var next = device
        next.snapshot.transactions.put(entry)
        if book.trading { try next.snapshot.verifyTradeChanges(from:data) }
        if !entry.note.trimmed.isEmpty {
            var notes = settings.categoryNotes ?? [:]
            let history = (notes[entry.categoryId] ?? []).filter { $0 != entry.note }
            notes[entry.categoryId] = Array(([entry.note] + history).prefix(10))
            next.snapshot.settings.categoryNotes = notes
            next.snapshot.settings.settingsUpdatedAt = nowMS()
        }
        for (key, bytes) in images where entry.attachments.contains(key) {
            try writeImage(bytes, key:key)
            next.pending.insert(key)
        }
        let previous = data
        next.logs.insert(Event(details:"保存 · \(book.name) · \(data.display(entry.amount))"),at:0)
        try persist(next)
        undoData = previous
        anchor = entry.time
        if settings.enableHaptics != false {
            let level = settings.hapticStrength ?? 2
            if level > 0 { UIImpactFeedbackGenerator(style:level == 1 ? .light : level == 3 ? .heavy : .medium).impactOccurred() }
        }
        if settings.enableSound != false { AudioServicesPlaySystemSound(1104) }
        queueSync()
    }
    func undo() {
        guard let old = undoData else { return }
        func revert<T:Record>(_ before:[T], _ now:[T]) -> [T] {
            let previous = Dictionary(uniqueKeysWithValues:before.map { ($0.id,$0) })
            var rows = now
            for i in rows.indices where rows[i] != previous[rows[i].id] {
                let stamp = (rows[i].updatedAt ?? 0) + 1
                if let prior = previous[rows[i].id] { rows[i] = prior }
                else { rows[i].isDeleted = true }
                rows[i].touch(max(stamp,nowMS()))
            }
            return rows
        }
        if edit("撤销上一步",undo:false,{ snapshot in
            snapshot.transactions = revert(old.transactions,snapshot.transactions)
            snapshot.categories = revert(old.categories,snapshot.categories)
            snapshot.categoryGroups = revert(old.categoryGroups,snapshot.categoryGroups)
            snapshot.ledgers = revert(old.ledgers,snapshot.ledgers)
            snapshot.settings = old.settings
            snapshot.currentLedgerId = old.currentLedgerId
        }) { undoData = nil }
    }
    private func imagePath(_ key:String) throws -> URL {
        guard Network.validKey(key) else { throw LedgerError("附件编号无效") }
        return base.appending(path:"image-" + key)
    }
    func writeImage(_ data:Data,key:String) throws {
        try data.write(to:imagePath(key),options:[.atomic,.completeFileProtection])
    }
    func photo(_ key:String) async throws -> Data {
        let url = try imagePath(key)
        if let bytes = try? Data(contentsOf:url) { return bytes }
        guard let session = secrets.session, !locked else { throw LedgerError("该图不在本机，请登录原账号下载") }
        let bytes = try await Network.image(key,token:session.token)
        guard session == secrets.session else { throw CancellationError() }
        try writeImage(bytes,key:key)
        return bytes
    }
    private func saveMedia(_ value:inout Snapshot) throws {
        let referenced = Set(value.transactions.flatMap(\.attachments))
        for (key,bytes) in value.media ?? [:] where referenced.contains(key) {
            if let old = try? Data(contentsOf:imagePath(key)), old != bytes { throw LedgerError("同名附件冲突，未覆盖本地图片") }
            try writeImage(bytes,key:key)
        }
        value.media = nil
    }
    func backup() async throws -> Snapshot {
        var copy = data
        let version = revision
        var images = [String:Data]()
        for key in Set(copy.transactions.live.flatMap(\.attachments)) {
            images[key] = try await photo(key)
        }
        guard revision == version else { throw LedgerError("数据已更新，请重新备份") }
        copy.media = images
        return copy
    }
    func restore(_ incoming: Snapshot, csv:Bool) throws {
        var copy = incoming
        guard !copy.books.isEmpty else { throw LedgerError("没有可以导入的账本") }
        let keys = Set(copy.media?.keys.map { $0 } ?? [])
        try saveMedia(&copy)
        let previous = data
        try update("导入备份") { next in
            if csv || next.snapshot.books.isEmpty { next.snapshot = copy }
            else { next.snapshot.merge(copy) }
            next.pending.formUnion(keys)
            next.autoSync = false
            next.davAuto = false
            next.welcomed = true
        }
        undoData = previous
    }
    func perform(_ work: @MainActor @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await work() }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }
    func signIn(_ session:Session) async throws {
        guard device.owner == nil || device.owner?.id == session.user.id else { throw LedgerError("请先使用原账号登录，避免混合不同用户的数据") }
        let remote = try await Network.synchronize(data, token:session.token,upload:false,pending:[:])
        var value = secrets
        value.session = session
        try configure(value)
        try update("登录并拉取云端数据") { next in
            if next.snapshot.books.isEmpty { next.snapshot = remote }
            else { next.snapshot.merge(remote) }
            next.owner = session.user
            next.autoSync = false
            next.welcomed = !next.snapshot.books.isEmpty
        }
        undoData = nil
    }
    func logout() async throws {
        syncTask?.cancel()
        let previous = secrets.session
        if let previous { _ = try? await Network.request("/auth/logout",method:"POST",auth:"Bearer " + previous.token) }
        try configure(Secrets())
        try persist(DeviceData())
        undoData = nil
        compose = nil
        for url in try FileManager.default.contentsOfDirectory(at:base,includingPropertiesForKeys:nil) where url.lastPathComponent.hasPrefix("image-") {
            try FileManager.default.removeItem(at:url)
        }
    }
    func queueSync() {
        guard device.autoSync, secrets.session != nil, !locked else { return }
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for:.seconds(max(1,settings.syncDebounceSeconds ?? 3)))
            guard !Task.isCancelled, device.autoSync, !busy else { return }
            perform { try await self.sync(upload:true) }
        }
    }
    func sync(upload:Bool) async throws {
        guard let session = secrets.session, !locked else { throw LedgerError("请先登录") }
        let pendingKeys = device.pending.intersection(Set(data.transactions.live.flatMap(\.attachments)))
        var uploads = [String:Data]()
        if upload {
            for key in pendingKeys { uploads[key] = try Data(contentsOf:imagePath(key)) }
        }
        let remote = try await Network.synchronize(data,token:session.token,upload:upload,pending:uploads)
        guard session == secrets.session else { return }
        try update(upload ? "双向同步成功" : "拉取云端成功") { next in
            next.snapshot.merge(remote)
            next.lastSync = nowMS()
            if upload { next.pending.subtract(pendingKeys) }
        }
        undoData = nil
    }
    func davBackup() async throws {
        let copy = try await backup()
        try await WebDAV(credentials:secrets).upload(copy)
        try update("WebDAV 备份成功") { $0.snapshot.settings.lastBackupTime = nowMS() }
    }
    func tick() {
        guard !loading, !failed, !locked, device.welcomed, !busy else { return }
        if !(settings.autoRecords ?? []).isEmpty {
            edit("",undo:false) { _ = $0.runRules(through:Date()) }
        }
        let age = nowMS() - max(0, settings.lastBackupTime ?? 0)
        let canBackup = device.davAuto && age >= Int64(min(60,max(1,settings.backupIntervalDays ?? 7))) * 86_400_000
        if canBackup && Date().timeIntervalSince(lastAttempt) > 3600 {
            lastAttempt = Date()
            perform { try await self.davBackup() }
        } else if device.autoSync && secrets.session != nil && nowMS() - (device.lastSync ?? 0) >= Int64(min(3600,max(10,settings.versionCheckIntervalFg ?? 60))) * 1000 {
            perform { try await self.sync(upload:true) }
        }
    }
    func updateShortcuts() {
        let valid = Set(data.books.map(\.id))
        let actions = (settings.homeQuickActions ?? []).filter { valid.contains($0.ledgerId) }.sorted { $0.order < $1.order }
        UIApplication.shared.shortcutItems = locked ? [] : actions.prefix(4).map {
            UIApplicationShortcutItem(type:$0.id,localizedTitle:$0.title,localizedSubtitle:nil,icon:UIApplicationShortcutIcon(type:.add),userInfo:nil)
        }
    }
}
