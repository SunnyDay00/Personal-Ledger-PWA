import Foundation

struct AccountSetup: Sendable {
    let scope: SettingsScope
    let name: String
    let migrating: @Sendable () async -> Void
}

extension LedgerDatabase {
    /// Onboarding is exclusively for a known empty, active guest dataset.
    /// Re-check after asynchronous work so a late response cannot replace a new session.
    func requireFirstRun(_ scope: SettingsScope) throws {
        try Task.checkCancellation()
        let identity = try syncIdentity()
        guard scope == SettingsScope(identity), identity.token.isEmpty,
            try rawSettings(identity.dataset)["isFirstRun"]?.flag == true,
            try !hasLocalEntities(identity.dataset),
            try storage.scalar(
                "SELECT record_id FROM records WHERE dataset=? AND collection='syncQueue' LIMIT 1",
                [.text(identity.dataset)]) == nil
        else { throw LedgerFailure.sourceChanged }
    }

    public func createFirstLedger(name: String, matching scope: SettingsScope, at time: Int64) throws {
        guard !transferring else { throw LedgerFailure.busy }
        try storage.transaction {
            try requireFirstRun(scope)
            let dataset = try activeID()
            // The original form validates the trimmed text but saves the entered name.
            _ = try writeNewLedger(
                name, kind: .accounting, currency: "CNY", theme: "#007AFF", at: time, dataset: dataset)
            try completeFirstRun(dataset)
        }
    }

    func completeFirstRun(_ dataset: String) throws {
        try Task.checkCancellation()
        guard let version = LedgerRelease.history.first?.version else { throw LedgerFailure.corrupt }
        var settings = Self.initialSettings(version: version)
        settings.merge(try rawSettings(dataset)) { _, saved in saved }
        settings["isFirstRun"] = .bool(false)
        try putSettings(settings, dataset: dataset)
    }

    /// Runs inside the account merge transaction, never on a failed or incomplete pull.
    func finishAccountSetup(_ setup: AccountSetup, dataset: String) throws {
        let books = try rows(.ledgers).filter { !$0.deleted }
        if let book = books.first {
            try remember(.ledger(book.required("id")))
        } else {
            guard try !rows(.transactions).contains(where: { !$0.deleted }) else { throw LedgerFailure.incomplete }
            let name = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try writeNewLedger(
                name.isEmpty ? "个人生活" : name, kind: .accounting, currency: "CNY",
                theme: "#007AFF", at: Self.timestamp, dataset: dataset)
        }
        _ = try reconcile(dataset)
        try completeFirstRun(dataset)
    }
}
