import Foundation

struct SyncIdentity: Sendable, Equatable {
    let dataset: String
    let token: String
    let user: String
    let locked: Bool
    init(lockedDataset: String, owner: String) {
        dataset = lockedDataset
        user = owner
        token = ""
        locked = true
    }

    init(dataset: String, settings: Fields) {
        self.dataset = dataset
        locked = false
        token = settings.sessionFields?.text("token") ?? ""
        user = settings.sessionFields?["user"]?.object?.text("id") ?? ""
    }
}

extension LedgerDatabase {
    func syncIdentity() throws -> SyncIdentity {
        let dataset = try activeID()
        return try SyncIdentity(dataset: dataset, settings: rawSettings(dataset))
    }
    func checkIdentity(_ original: SyncIdentity) throws {
        try Task.checkCancellation()
        let current = try original.locked ? lockedIdentity() : syncIdentity()
        guard current == original else { throw LedgerFailure.sourceChanged }
    }
    func beginTransfer() throws {
        guard !transferring else { throw LedgerFailure.busy }
        transferring = true
    }

    func accountRequest(
        _ path: String, identity: SyncIdentity, body: Fields? = nil,
        initialToken: String? = nil, timeout: TimeInterval = 15,
        image: (key: String, bytes: Data, mime: String)? = nil
    ) async throws -> Fields {
        guard !identity.locked || (path == "/auth/login" && initialToken == nil && image == nil && body != nil)
        else {
            throw LedgerFailure.reauthenticationRequired
        }
        guard let url = URL(string: "https://sync.sssr.edu.kg" + path) else { throw LedgerFailure.invalidRecord }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        let token = initialToken ?? identity.token
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpMethod = body == nil && image == nil ? "GET" : "POST"
        if let body { request.httpBody = try canonical(body) }
        if let image {
            guard image.key.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw LedgerFailure.invalidRecord
            }
            request.httpBody = image.bytes
            request.setValue(image.key, forHTTPHeaderField: "X-Image-Key")
            request.setValue(image.mime, forHTTPHeaderField: "Content-Type")
        }
        for attempt in 0...1 {
            try checkIdentity(identity)
            let response: LedgerResponse
            do { response = try await transfer(request) } catch let error as URLError
                where error.code == .timedOut && request.httpMethod == "GET" && path.hasPrefix("/sync/")
                && attempt == 0
            { continue }
            try checkIdentity(identity)
            guard response.ok else {
                let message: String
                switch response.status {
                case 401: message = identity.token.isEmpty ? "用户名或密码错误" : "登录已失效，请重新登录"
                case 403: message = "无权执行此操作，请检查账号或邀请码"
                case 409: message = "账号已存在"
                case 429: message = "请求过于频繁，请稍后重试"
                default: message = "服务器请求失败（\(response.status)）"
                }
                throw TransferFailure(message, status: response.status)
            }
            return try JSONDecoder().decode(Fields.self, from: response.data)
        }
        throw LedgerFailure.unavailable
    }

    public func signIn(_ form: LoginForm) async throws {
        try await signIn(form, setup: nil)
    }

    /// The initial full pull must succeed before the account can own the first ledger.
    public func signInForSetup(
        _ form: LoginForm, ledgerName: String, matching scope: SettingsScope,
        migrating: @escaping @Sendable () async -> Void = {}
    ) async throws {
        try await signIn(form, setup: AccountSetup(scope: scope, name: ledgerName, migrating: migrating))
    }

    private func signIn(_ form: LoginForm, setup: AccountSetup?) async throws {
        let body = try form.payload()
        try beginTransfer()
        defer { transferring = false }
        let old = try syncIdentity()
        guard old.token.isEmpty else { throw LedgerFailure.sourceChanged }
        if let setup { try requireFirstRun(setup.scope) }
        let session = try await accountRequest(
            form.registering ? "/auth/register" : "/auth/login", identity: old, body: body)
        let token = try session.required("token")
        guard let user = session["user"]?.object, !user.text("id").isEmpty, !user.text("username").isEmpty,
            session["expiresAt"]?.millis != nil
        else { throw LedgerFailure.invalidRecord }
        // Only a successful full read can establish that a new account is empty.
        if let setup { await setup.migrating() }
        let result = try await accountRequest(
            "/sync/pull?since=0", identity: old, initialToken: token, timeout: 45)
        let pull = try CloudPull(result)
        try storage.transaction {
            if let setup { try requireFirstRun(setup.scope) }
            var settings = try rawSettings(old.dataset)
            settings["authMode"] = .string("authenticated")
            settings["authSession"] = .object(session)
            settings["lastSyncVersion"] = .number(0)
            try putSettings(settings, dataset: old.dataset)
            try mergeCloud(pull, dataset: old.dataset)
            if let setup {
                try finishAccountSetup(setup, dataset: old.dataset)
                try transferLog(old.dataset, file: "D1 Sync", message: "仅拉取恢复成功", download: true)
                return
            }
            if pull.isEmpty, try hasLocalEntities(old.dataset) { try queueInitialUpload(old.dataset) }
        }
        if setup != nil { return }
        if try !storage.records(old.dataset, .syncQueue).isEmpty {
            do { try await synchronize(try syncIdentity(), manual: false, initial: pull.isEmpty) } catch {
                throw TransferFailure("账号已登录，但同步未完全完成，请稍后重试")
            }
        } else {
            try transferLog(old.dataset, file: "D1 Sync", message: "仅拉取恢复成功", download: true)
        }
    }

    public func setLogoutPeriod(_ period: SessionPeriod) async throws {
        try beginTransfer()
        defer { transferring = false }
        let identity = try syncIdentity()
        guard !identity.token.isEmpty else { throw TransferFailure("请先登录账号") }
        let result = try await accountRequest(
            "/auth/session", identity: identity, body: ["logoutAfter": .string(period.rawValue)])
        try updateSession(result, identity: identity)
    }

    private func updateSession(_ result: Fields, identity: SyncIdentity) throws {
        guard result["user"]?.object?.text("id") == identity.user,
            SessionPeriod(rawValue: result.text("logoutAfter")) != nil, result["expiresAt"]?.millis != nil
        else { throw LedgerFailure.invalidRecord }
        var settings = try rawSettings(identity.dataset)
        guard var session = settings.sessionFields else { throw LedgerFailure.sourceChanged }
        for key in ["expiresAt", "logoutAfter", "user"] { session[key] = result[key] }
        settings["authSession"] = .object(session)
        try putSettings(settings, dataset: identity.dataset)
    }

    /// A legacy session without a logout policy must be validated, even if its
    /// historical deadline has passed. Offline or malformed replies are not expiry.
    public func validateSession(online: Bool) async throws {
        try beginTransfer()
        defer { transferring = false }
        let identity = try syncIdentity()
        guard !identity.token.isEmpty else { return }
        if let deadline = try accountPreferences().expiry, deadline <= Self.timestamp {
            try await automaticExit(identity)
            return
        }
        guard online else { return }
        do {
            let response = try await accountRequest("/auth/me", identity: identity, timeout: 2.5)
            try updateSession(response, identity: identity)
        } catch let error as TransferFailure where error.status == 401 {
            try checkIdentity(identity)
            try await automaticExit(identity)
        }
    }

    public func logoutAndReset(matching expected: SettingsScope? = nil) async throws {
        try beginTransfer()
        defer { transferring = false }
        let identity = try syncIdentity()
        if let expected, expected != SettingsScope(identity) { throw LedgerFailure.sourceChanged }
        try await resetDevice(identity)
    }

    /// Switch to a new empty native dataset in the same transaction as local
    /// cleanup. Keeping an active identity prevents a second legacy import.
    func resetDevice(_ identity: SyncIdentity) async throws {
        guard try syncIdentity() == identity else { throw LedgerFailure.sourceChanged }
        try storage.transaction {
            let fresh = UUID().uuidString
            try putSettings(["isFirstRun": .bool(true), "authMode": .string("guest")], dataset: fresh)
            try storage.run(
                "UPDATE identity SET active=? WHERE singleton=1 AND active=?",
                [.text(fresh), .text(identity.dataset)])
            guard try activeID() == fresh else { throw LedgerFailure.sourceChanged }
            try storage.run("DELETE FROM records WHERE dataset=?", [.text(identity.dataset)])
        }
        if !identity.token.isEmpty, let url = URL(string: "https://sync.sssr.edu.kg/auth/logout") {
            var request = URLRequest(url: url, timeoutInterval: 2.5)
            request.httpMethod = "POST"
            request.setValue("Bearer " + identity.token, forHTTPHeaderField: "Authorization")
            _ = try? await transfer(request)
        }
    }
}
