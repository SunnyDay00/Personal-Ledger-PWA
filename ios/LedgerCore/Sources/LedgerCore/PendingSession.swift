import Foundation

extension LedgerDatabase {
    static let sessionLock = "native-pending-account"

    func lockedIdentity() throws -> SyncIdentity {
        let dataset = try currentDataset()
        guard let lock = try storage.records(dataset, .preferences, id: Self.sessionLock).first else {
            throw LedgerFailure.sourceChanged
        }
        return SyncIdentity(lockedDataset: dataset, owner: try lock.value.required("owner"))
    }

    // Called without suspension between checking the outbox and protecting the
    // dataset. An explicit, confirmed logout still follows the original reset path.
    private func protectPending(_ identity: SyncIdentity) throws -> Bool {
        try checkIdentity(identity)
        guard
            try storage.scalar(
                "SELECT 1 FROM records WHERE dataset=? AND collection IN ('syncQueue','pending_uploads') LIMIT 1",
                [.text(identity.dataset)]) != nil
        else { return false }
        guard !identity.user.isEmpty else { throw LedgerFailure.invalidRecord }
        try storage.transaction {
            var settings = try rawSettings(identity.dataset)
            settings["authMode"] = .string("locked")
            settings["authSession"] = nil
            try putSettings(settings, dataset: identity.dataset)
            try storage.save(
                identity.dataset, .preferences,
                SourceRecord(id: Self.sessionLock, value: ["owner": .string(identity.user)]))
        }
        return true
    }

    // Avoid flashing balances on a cold start if the device expired offline.
    public func protectExpiredSession() throws {
        guard !transferring, let expiry = try accountPreferences().expiry, expiry <= Self.timestamp else { return }
        if try protectPending(syncIdentity()) { throw LedgerFailure.reauthenticationRequired }
    }

    func automaticExit(_ identity: SyncIdentity) async throws {
        if try protectPending(identity) { throw LedgerFailure.reauthenticationRequired }
        try await resetDevice(identity)
    }

    // No initial seeding, merge, or upload until the server has authenticated
    // exactly the original user. A failed attempt leaves the lock intact.
    public func resumePendingAccount(_ form: LoginForm) async throws {
        guard !form.registering else { throw LedgerFailure.invalidRecord }
        try beginTransfer()
        defer { transferring = false }
        let locked = try lockedIdentity()
        let session = try await accountRequest("/auth/login", identity: locked, body: form.payload())
        guard let user = session["user"]?.object, user.text("id") == locked.user else {
            throw TransferFailure("请使用原账号登录，待同步数据已保留")
        }
        guard !user.text("username").isEmpty, !session.text("token").isEmpty,
            let expires = session["expiresAt"]?.millis,
            session.text("logoutAfter") == "permanent" || expires > Self.timestamp
        else {
            throw LedgerFailure.invalidRecord
        }
        try checkIdentity(locked)
        try storage.transaction {
            var settings = try rawSettings(locked.dataset)
            settings["authSession"] = .object(session)
            settings["authMode"] = .string("authenticated")
            try putSettings(settings, dataset: locked.dataset)
            try storage.run(
                "DELETE FROM records WHERE dataset=? AND collection='devicePreferences' AND record_id=?",
                [.text(locked.dataset), .text(Self.sessionLock)])
            guard try syncIdentity().user == locked.user else { throw LedgerFailure.sourceChanged }
        }
    }
}
