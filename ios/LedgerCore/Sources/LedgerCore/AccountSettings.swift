import Foundation

public struct TransferFailure: Error, Sendable {
    public let message: String
    public let status: Int?
    init(_ message: String, status: Int? = nil) {
        self.message = message
        self.status = status
    }
}

typealias LedgerTransfer = @Sendable (URLRequest) async throws -> LedgerResponse
struct LedgerResponse: Sendable {
    let status: Int
    let data: Data
    var etag: String?
    var ok: Bool { (200..<300).contains(status) }

    static func send(_ request: URLRequest) async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = request.timeoutInterval
        let session = URLSession(configuration: config, delegate: NoImageRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LedgerFailure.unavailable }
        return Self(status: http.statusCode, data: data, etag: http.value(forHTTPHeaderField: "ETag"))
    }
}

public enum SessionPeriod: String, Sendable, CaseIterable {
    case permanent, week, month, year
    public var label: String {
        switch self {
        case .permanent: "从不（默认）"
        case .week: "一周"
        case .month: "一个月"
        case .year: "一年"
        }
    }
}

public struct LoginForm: Sendable {
    public var username = "", password = "", invite = ""
    public var registering = false
    public init() {}
    func payload() throws -> Fields {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = invite.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else { throw TransferFailure("请填写用户名和密码") }
        guard password.utf16.count >= 8 else { throw TransferFailure("密码至少 8 位") }
        var data: Fields = ["username": .string(name), "password": .string(password)]
        if registering {
            guard !code.isEmpty else { throw TransferFailure("请填写注册邀请码") }
            data["inviteCode"] = .string(code)
        }
        return data
    }
}

public struct SyncTiming: Sendable, Equatable {
    public var delay = 3, foreground = 10, background = 20
    public init() {}
    init(_ fields: Fields) {
        delay = Int(fields["syncDebounceSeconds"]?.millis ?? 3)
        foreground = Int(fields["versionCheckIntervalFg"]?.millis ?? 10)
        background = Int(fields["versionCheckIntervalBg"]?.millis ?? 20)
    }
    var values: Fields {
        [
            "syncDebounceSeconds": .count(max(1, delay == 0 ? 3 : delay)),
            "versionCheckIntervalFg": .count(max(2, foreground == 0 ? 10 : foreground)),
            "versionCheckIntervalBg": .count(max(2, background == 0 ? 20 : background)),
        ]
    }
}

public struct DAVForm: Sendable, Equatable {
    public var url = "", user = "", password = ""
    public var reminder = 7, interval = 7
    public var automatic = false
    public var complete: Bool { !url.isEmpty && !user.isEmpty && !password.isEmpty }
    public init() {}
    init(_ fields: Fields) {
        url = fields.text("webdavUrl")
        user = fields.text("webdavUser")
        password = fields.text("webdavPass")
        automatic = fields["backupAutoEnabled"]?.flag == true
        reminder = Int(min(60, max(0, fields["backupReminderDays"]?.millis ?? 7)))
        interval = Int(min(60, max(1, fields["backupIntervalDays"]?.millis ?? 7)))
    }
    var values: Fields {
        [
            "webdavUrl": .string(url), "webdavUser": .string(user), "webdavPass": .string(password),
            "enableCloudSync": .bool(false), "backupReminderDays": .count(min(60, max(0, reminder))),
            "backupAutoEnabled": .bool(automatic), "backupIntervalDays": .count(min(60, max(1, interval))),
        ]
    }
}

public struct AccountPreferences: Sendable, Equatable {
    public let username: String?
    public let period: SessionPeriod
    public let expiry: Int64?
    public let timing: SyncTiming
    public let lastAuto: Int64?
    public let lastBackup: Int64?
    public let automatic: Bool
    public let interval: Int
    public let reminder: Int
    public let version: Int64
    public let policyKnown: Bool
    public let needsSetup: Bool

    init(_ settings: Fields) {
        let auth = settings.sessionFields
        username = auth?["user"]?.object?["username"]?.string
        let policy = SessionPeriod(rawValue: auth?.text("logoutAfter") ?? "")
        policyKnown = policy != nil
        period = policy ?? .permanent
        expiry = period == .permanent ? nil : auth?["expiresAt"]?.millis
        timing = SyncTiming(settings)
        lastAuto = settings["lastAutoBackupTime"]?.millis
        lastBackup = settings["lastBackupTime"]?.millis
        let dav = DAVForm(settings)
        automatic = dav.complete && dav.automatic
        interval = dav.interval
        reminder = dav.complete ? dav.reminder : 0
        version = settings["lastSyncVersion"]?.millis ?? 0
        needsSetup = settings["isFirstRun"]?.flag == true
    }
}

extension Dictionary where Key == String, Value == LedgerValue {
    var sessionFields: Fields? {
        guard text("authMode") == "authenticated", let session = self["authSession"]?.object,
            !session.text("token").isEmpty
        else { return nil }
        return session
    }
}

/// No credentials or remote response bodies in diagnostics, sync logs or home state.
extension LedgerDatabase {
    static var timestamp: Int64 { Int64(Date.now.timeIntervalSince1970 * 1000) }
    func rawSettings(_ dataset: String) throws -> Fields {
        try storage.records(dataset, .settings, id: "main").first?.value["value"]?.object ?? [:]
    }

    func putSettings(_ values: Fields, dataset: String) throws {
        try storage.save(
            dataset, .settings,
            SourceRecord(id: "main", value: ["key": .string("main"), "value": .object(values)]))
    }

    public func accountPreferences() throws -> AccountPreferences {
        try AccountPreferences(rawSettings(activeID()))
    }
    public func backupForm() throws -> DAVForm { try DAVForm(rawSettings(activeID())) }
    public func saveSyncTiming(_ timing: SyncTiming) throws {
        try apply([LocalEdit(.settings, id: "main", changes: timing.values)], at: Self.timestamp)
    }

    public func saveBackupForm(_ form: DAVForm, replacing original: DAVForm) throws {
        guard try backupForm() == original else { throw LedgerFailure.sourceChanged }
        try apply([LocalEdit(.settings, id: "main", changes: form.values)], at: Self.timestamp)
    }

    func transferLog(
        _ dataset: String, file: String, message: String, failure: Bool = false, full: Bool = true,
        download: Bool = false
    )
        throws
    {
        guard try activeID() == dataset else { throw LedgerFailure.sourceChanged }
        let id = UUID().uuidString.lowercased()
        let values: Fields = [
            "id": .string(id), "timestamp": .number(Decimal(Self.timestamp)), "file": .string(file),
            "type": .string(full ? "full" : "incremental"), "action": .string(download ? "download" : "upload"),
            "status": .string(failure ? "failure" : "success"), "message": .string(message),
        ]
        try storage.save(dataset, .backupLogs, SourceRecord(id: id, value: values))
    }

    public func syncLogs() throws -> [Fields] {
        try rows(.backupLogs).sorted { ($0["timestamp"]?.millis ?? 0) > ($1["timestamp"]?.millis ?? 0) }
    }
}
