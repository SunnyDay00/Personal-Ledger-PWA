import Foundation

extension LedgerDatabase {
    /// Only these two device preferences are editable from the home screen.
    /// Neither belongs in settings, operation logs or the account sync queue.
    public enum NavigationPreference: Sendable {
        case ledger(String)
        case assistant(Bool)
    }

    public func remember(_ preference: NavigationPreference) throws {
        let dataset = try activeID()
        let key: String
        let raw: String
        switch preference {
        case .ledger(let id):
            guard let book = try storage.records(dataset, .ledgers, id: id).first,
                !CloudFormat.local(book.value, table: .ledgers).deleted
            else { throw LedgerFailure.invalidRecord }
            key = "lastLedgerId"
            raw = id
        case .assistant(let enabled):
            key = "personal-ledger-stats-mode"
            raw = enabled ? "ai" : "stats"
        }
        try storage.save(dataset, .preferences, SourceRecord(id: key, value: ["raw": .string(raw)]))
    }

    /// Recheck the exact rows shown when the user confirmed a batch or tapped undo.
    /// The actor cannot yield between checking, applying the batch and reading its revisions.
    public func updateExistingTransactions(
        _ originals: [Fields], changes: Fields, at time: Int64, batch: Bool = false
    ) throws
        -> [Fields]
    {
        let dataset = try activeID()
        let allowed: Set<String> = ["categoryId", "note", "date", "isDeleted"]
        guard !originals.isEmpty, !changes.isEmpty, allowed.isSuperset(of: changes.keys)
        else { throw LedgerFailure.invalidRecord }
        func current(_ id: String) throws -> Fields {
            guard let row = try storage.records(dataset, .transactions, id: id).first else {
                throw LedgerFailure.sourceChanged
            }
            return CloudFormat.local(row.value, table: .transactions)
        }
        return try storage.transaction {
            var ids = Set<String>()
            let edits = try originals.map { row -> LocalEdit in
                let id = try row.required("id")
                guard ids.insert(id).inserted, try current(id) == row else { throw LedgerFailure.sourceChanged }
                if row.deleted {
                    guard changes == ["isDeleted": .bool(false)] else { throw LedgerFailure.invalidRecord }
                }
                return LocalEdit(.transactions, id: id, changes: changes)
            }
            let grouped = batch || edits.count > 1
            try writeValidated(edits, dataset: dataset, time: time, logOperations: !grouped)
            if grouped { try recordBatch(originals, changes: changes, at: time, dataset: dataset) }
            return try edits.map { try current($0.id) }
        }
    }
}
