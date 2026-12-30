import Foundation

public enum LedgerManagementError: Error, Equatable, Sendable {
    case lastLedger
    case currentLedger
    case invalidName
    case invalidCurrency
}

/// Capture exactly the ledger and live transactions the user saw before confirming removal.
public struct LedgerRemoval: Sendable, Identifiable {
    public let ledger: Fields
    public var id: String { ledger["id"]?.string ?? "" }
    public var name: String { ledger["name"]?.string ?? "" }
    let visible: [Fields]

    public init(ledger: Fields, transactions: [Fields]) {
        self.ledger = ledger
        visible = transactions.filter { !$0.deleted && $0["ledgerId"] == ledger["id"] }
    }

    func matches(_ transactions: [Fields]) -> Bool {
        let live = transactions.filter { !$0.deleted }
        guard live.count == visible.count else { return false }
        let current = Dictionary(
            live.map { ($0["id"]?.string ?? "", $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        for item in visible {
            guard let id = item["id"]?.string, seen.insert(id).inserted, current[id] == item else { return false }
        }
        return true
    }
}

extension LedgerDatabase {
    /// The original bottom-tab form always starts with the default blue theme.
    /// New ledger, initial categories, operation, outbox and lastLedgerId commit together.
    public func createLedger(name: String, kind: LedgerKind, currency: String, at time: Int64) throws -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw LedgerManagementError.invalidName }
        guard LedgerCurrencies.names[currency] != nil else { throw LedgerManagementError.invalidCurrency }
        let dataset = try activeID()
        let id = UUID().uuidString.lowercased()
        let ledger = LocalEdit(
            .ledgers, id: id,
            changes: [
                "name": .string(title), "themeColor": .string("#007AFF"), "ledgerType": .string(kind.rawValue),
                "displayCurrency": .string(currency), "createdAt": .number(Decimal(time)),
                "isDeleted": .bool(false),
            ])
        let edits = [ledger] + LedgerTemplates.categories(ledgerID: id, kind: kind, at: time)
        try storage.transaction {
            for edit in edits {
                guard try storage.records(dataset, edit.table, id: edit.id).isEmpty else {
                    throw LedgerFailure.sourceChanged
                }
            }
            try writeValidated(edits, dataset: dataset, time: time, logOnly: .ledgers)
            try remember(.ledger(id))
        }
        return id
    }

    /// P18 only permits removal of another ledger. The settings editor has a separate flow.
    public func deleteInactiveLedger(_ request: LedgerRemoval, currentID: String, at time: Int64) throws {
        let dataset = try activeID()
        try storage.transaction {
            let books = try rows(.ledgers).filter { !$0.deleted }
            guard books.count > 1 else { throw LedgerManagementError.lastLedger }
            guard !request.id.isEmpty, request.id != currentID else { throw LedgerManagementError.currentLedger }
            guard books.contains(where: { $0["id"] == .string(currentID) }),
                books.contains(request.ledger)
            else { throw LedgerFailure.sourceChanged }
            let remembered = try storage.records(dataset, .preferences, id: "lastLedgerId").first?.value["raw"]?
                .string
            if let remembered, remembered != currentID, books.contains(where: { $0["id"] == .string(remembered) })
            {
                throw LedgerFailure.sourceChanged
            }
            let affected = try rows(.transactions).filter { $0["ledgerId"] == .string(request.id) }
            guard request.matches(affected) else { throw LedgerFailure.sourceChanged }

            // Re-queue even earlier tombstones as in DELETE_LEDGER. Never purge category,
            // group, image or pending-upload records as a side effect of this operation.
            let deletion: Fields = ["isDeleted": .bool(true)]
            var edits = [LocalEdit(.ledgers, id: request.id, changes: deletion)]
            for row in affected {
                edits.append(LocalEdit(.transactions, id: try row.required("id"), changes: deletion))
            }
            try writeValidated(edits, dataset: dataset, time: time, logOnly: .ledgers)
            try remember(.ledger(currentID))
        }
    }
}
