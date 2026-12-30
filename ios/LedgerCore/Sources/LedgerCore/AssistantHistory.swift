import Foundation

// Keep the complete legacy records. Known fields are projected for the assistant,
// but changing a title or summary must not discard unrecognised fields.
public struct AssistantConversation: Identifiable, Equatable, Sendable {
    let source: SourceRecord
    public var id: String { source.id }
    public var title: String { source.value["title"]?.string ?? "新对话" }
    public var defaultLedgerID: String { source.value["defaultLedgerId"]?.string ?? "" }
    public var createdAt: Int64 { source.value["createdAt"]?.millis ?? 0 }
    public var updatedAt: Int64 { source.value.updated }
    public var contextSummary: String? { source.value["contextSummary"]?.string }
    public var summarizedThroughMessageID: String? { source.value["summarizedThroughMessageId"]?.string }

    func updating(_ changes: Fields) -> Self {
        Self(source: SourceRecord(id: id, value: source.value.merging(changes) { _, new in new }))
    }
}

public struct AssistantTrace: Equatable, Sendable {
    public let fields: Fields
    public init(fields: Fields) { self.fields = fields }
    public var tool: String { fields["tool"]?.string ?? "" }
    public var label: String { fields["label"]?.string ?? "" }
    public var ledgerNames: [String] { fields["ledgerNames"]?.array?.compactMap(\.string) ?? [] }
    public var dateRange: String? { fields["dateRange"]?.string }
    public var filters: [String] { fields["filters"]?.array?.compactMap(\.string) ?? [] }
    public var recordCount: Int64? { fields["recordCount"]?.millis }
    public var truncated: Bool { fields["truncated"]?.flag == true }
}

public struct AssistantMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public enum Status: String, Sendable { case complete, streaming, cancelled, error }
    let source: SourceRecord
    public var id: String { source.id }
    public var conversationID: String { source.value["conversationId"]?.string ?? "" }
    public var role: Role? { source.value["role"]?.string.flatMap(Role.init(rawValue:)) }
    public var status: Status? { source.value["status"]?.string.flatMap(Status.init(rawValue:)) }
    public var content: String { source.value["content"]?.string ?? "" }
    public var createdAt: Int64 { source.value["createdAt"]?.millis ?? 0 }
    public var queryTraces: [AssistantTrace] {
        (source.value["queryTraces"]?.array ?? []).compactMap { item in
            guard let fields = item.object else { return nil }
            return AssistantTrace(fields: fields)
        }
    }
}

public struct AssistantHistory: Sendable {
    let dataset: String
    public let conversations: [AssistantConversation]
    public let active: AssistantConversation
    public let messages: [AssistantMessage]

    public enum Action: Sendable {
        case restore
        case new
        case select(String)
        case delete(String, in: AssistantHistory)
        case clear(AssistantHistory)
    }
}

extension LedgerDatabase {
    private static let currentConversationKey = "personal-ledger-ai-active-conversation"

    func conversationList(_ dataset: String) throws -> [AssistantConversation] {
        try storage.records(dataset, .aiConversations).map(AssistantConversation.init(source:)).sorted {
            $0.updatedAt == $1.updatedAt ? $0.id > $1.id : $0.updatedAt > $1.updatedAt
        }
    }

    func conversationMessages(_ dataset: String, _ id: String) throws -> [AssistantMessage] {
        try storage.records(dataset, .aiMessages).filter { $0.value["conversationId"] == .string(id) }
            .map(AssistantMessage.init(source:)).sorted { $0.createdAt < $1.createdAt }
    }

    func selectedConversationID(_ dataset: String) throws -> String? {
        try storage.records(dataset, .preferences, id: Self.currentConversationKey).first?.value["raw"]?.string
    }

    /// Called when opening the assistant, never during a migration or home refresh.
    /// No account queue, operation log, configuration write or model request.
    public func assistantHistory(
        _ action: AssistantHistory.Action, ledgerID: String, at time: Int64
    ) throws -> AssistantHistory {
        let dataset = try activeID()
        return try storage.transaction {
            var conversations = try conversationList(dataset)
            let stored = try selectedConversationID(dataset)
            var selected = stored
            var create = false
            switch action {
            case .restore: break
            case .select(let id):
                guard conversations.contains(where: { $0.id == id }) else { throw LedgerFailure.sourceChanged }
                selected = id
            case .new:
                create = true
            case .delete(let id, let expected):
                guard expected.dataset == dataset, stored == expected.active.id,
                    let target = expected.conversations.first(where: { $0.id == id }),
                    conversations.contains(target)
                else { throw LedgerFailure.sourceChanged }
                let messages = try conversationMessages(dataset, id)
                guard id != expected.active.id || messages == expected.messages else {
                    throw LedgerFailure.sourceChanged
                }
                for message in messages {
                    try deleteAssistantMessage(dataset, id: message.id)
                }
                try storage.run(
                    "DELETE FROM records WHERE dataset=? AND collection='aiConversations' AND record_id=?",
                    [.text(dataset), .text(target.id)])
                conversations.removeAll { $0.id == target.id }
            case .clear(let expected):
                guard expected.dataset == dataset, stored == expected.active.id,
                    expected.conversations == conversations,
                    try conversationMessages(dataset, expected.active.id) == expected.messages
                else { throw LedgerFailure.sourceChanged }
                try storage.run(
                    "DELETE FROM records WHERE dataset=? AND collection IN ('aiMessages','aiConversations')",
                    [.text(dataset)])
                conversations = []
            }
            let active: AssistantConversation
            if !create, let found = conversations.first(where: { $0.id == selected }) ?? conversations.first {
                active = found
            } else {
                guard time > 0, let ledger = try storage.records(dataset, .ledgers, id: ledgerID).first,
                    !CloudFormat.local(ledger.value, table: .ledgers).deleted
                else { throw LedgerFailure.invalidRecord }
                let id = UUID().uuidString.lowercased()
                let row = SourceRecord(
                    id: id,
                    value: [
                        "id": .string(id), "title": .string("新对话"), "defaultLedgerId": .string(ledgerID),
                        "createdAt": .number(Decimal(time)), "updatedAt": .number(Decimal(time)),
                    ])
                try storage.save(dataset, .aiConversations, row)
                active = AssistantConversation(source: row)
                conversations = try conversationList(dataset)
            }
            if stored != active.id {
                let device = SourceRecord(id: Self.currentConversationKey, value: ["raw": .string(active.id)])
                try storage.save(dataset, .preferences, device)
            }
            return AssistantHistory(
                dataset: dataset, conversations: conversations, active: active,
                messages: try conversationMessages(dataset, active.id))
        }
    }

    func deleteAssistantMessage(_ dataset: String, id: String) throws {
        try storage.run(
            "DELETE FROM records WHERE dataset=? AND collection='aiMessages' AND record_id=?",
            [.text(dataset), .text(id)])
    }
}
