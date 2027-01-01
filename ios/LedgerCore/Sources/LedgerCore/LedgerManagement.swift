import Foundation

public enum LedgerManagementError: Error, Equatable, Sendable {
    case lastLedger
    case currentLedger
    case invalidName
    case invalidCurrency
    case invalidTheme
    case lockedType
}

public struct LedgerEditor: Sendable, Equatable {
    public static let themes = [
        "#007AFF", "#FF9500", "#34C759", "#AF52DE", "#FF2D55", "#5856D6", "#5AC8FA", "#FFCC00",
    ]
    public let original: Fields?
    public var name: String
    public var theme: String
    public var currency: String
    public var kind: LedgerKind

    public init(_ ledger: Fields? = nil) {
        original = ledger
        name = ledger?.text("name") ?? ""
        theme = ledger?.text("themeColor") ?? "#007AFF"
        let code = ledger?.text("displayCurrency") ?? ""
        currency = code.isEmpty ? "CNY" : code
        kind = ledger?.tradeBook == true ? .trading : .accounting
    }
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
        try insertLedger(
            name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind, currency: currency, theme: "#007AFF", at: time)
    }

    private func insertLedger(
        _ title: String, kind: LedgerKind, currency: String, theme: String, at time: Int64
    ) throws -> String {
        let dataset = try activeID()
        return try storage.transaction {
            try writeNewLedger(title, kind: kind, currency: currency, theme: theme, at: time, dataset: dataset)
        }
    }

    /// Caller owns the transaction, including the first-run flag when applicable.
    func writeNewLedger(
        _ title: String, kind: LedgerKind, currency: String, theme: String, at time: Int64, dataset: String
    ) throws -> String {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LedgerManagementError.invalidName
        }
        guard LedgerCurrencies.names[currency] != nil else { throw LedgerManagementError.invalidCurrency }
        guard LedgerEditor.themes.contains(theme) else { throw LedgerManagementError.invalidTheme }
        let id = UUID().uuidString.lowercased()
        let ledger = LocalEdit(
            .ledgers, id: id,
            changes: [
                "name": .string(title), "themeColor": .string(theme), "ledgerType": .string(kind.rawValue),
                "displayCurrency": .string(currency), "createdAt": .number(Decimal(time)),
                "isDeleted": .bool(false),
            ])
        let edits = [ledger] + LedgerTemplates.categories(ledgerID: id, kind: kind, at: time)
        for edit in edits {
            guard try storage.records(dataset, edit.table, id: edit.id).isEmpty else {
                throw LedgerFailure.sourceChanged
            }
        }
        try writeValidated(edits, dataset: dataset, time: time, logOnly: .ledgers)
        try remember(.ledger(id))
        return id
    }

    /// Editing a ledger never changes the current selection or replaces its categories.
    @discardableResult public func saveLedgerFromSettings(_ form: LedgerEditor, at time: Int64) throws -> String {
        guard let expected = form.original else {
            return try insertLedger(
                form.name, kind: form.kind, currency: form.currency, theme: form.theme, at: time)
        }
        let name = form.name
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LedgerManagementError.invalidName
        }
        guard LedgerCurrencies.names[form.currency] != nil else { throw LedgerManagementError.invalidCurrency }
        guard form.theme == expected.text("themeColor") || LedgerEditor.themes.contains(form.theme) else {
            throw LedgerManagementError.invalidTheme
        }
        let dataset = try activeID()
        let id = try expected.required("id")
        try storage.transaction {
            guard !expected.deleted, let stored = try storage.records(dataset, .ledgers, id: id).first,
                CloudFormat.local(stored.value, table: .ledgers) == expected
            else { throw LedgerFailure.sourceChanged }
            if (form.kind == .trading) != expected.tradeBook,
                try rows(.transactions).contains(where: { !$0.deleted && $0.text("ledgerId") == id })
            {
                throw LedgerManagementError.lockedType
            }
            let edit = LocalEdit(
                .ledgers, id: id,
                changes: [
                    "name": .string(name), "themeColor": .string(form.theme),
                    "ledgerType": .string(form.kind.rawValue), "displayCurrency": .string(form.currency),
                ])
            try writeValidated([edit], dataset: dataset, time: time)
        }
        return id
    }

    /// P18 only permits removal of another ledger. The settings editor has a separate flow.
    public func deleteInactiveLedger(_ request: LedgerRemoval, currentID: String, at time: Int64) throws {
        try removeLedger(request, currentID: currentID, nextID: currentID, at: time)
    }

    public func deleteLedgerFromSettings(
        _ request: LedgerRemoval, currentID: String, firstRemainingID: String, at time: Int64
    ) throws {
        let nextID = request.id == currentID ? firstRemainingID : currentID
        try removeLedger(request, currentID: currentID, nextID: nextID, at: time)
    }

    private func removeLedger(_ request: LedgerRemoval, currentID: String, nextID: String, at time: Int64) throws {
        let dataset = try activeID()
        try storage.transaction {
            let books = try rows(.ledgers).filter { !$0.deleted }
            guard books.count > 1 else { throw LedgerManagementError.lastLedger }
            guard !request.id.isEmpty, request.id != currentID || nextID != currentID else {
                throw LedgerManagementError.currentLedger
            }
            guard books.contains(where: { $0["id"] == .string(currentID) }),
                books.contains(where: { $0["id"] == .string(nextID) }), nextID != request.id,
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
            try remember(.ledger(nextID))
        }
    }
}
