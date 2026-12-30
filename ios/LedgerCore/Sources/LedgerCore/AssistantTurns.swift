import Foundation

/// An in-memory reply belongs to a specific snapshot, even if the visible tab changes.
public struct AssistantTurn: Sendable {
    public enum Input: Sendable {
        case question(String)
        case retry(String)
    }
    public enum Result: Sendable {
        case complete(String, traces: [AssistantTrace])
        case cancelled(String)
        case error(String)
    }

    public let snapshot: AssistantHistory
    public let context: [AssistantMessage]
    public let reply: AssistantMessage
    fileprivate let replacing: String?
}

extension LedgerDatabase {
    private func checkAssistantHistory(_ expected: AssistantHistory) throws {
        let dataset = try activeID()
        guard dataset == expected.dataset,
            try storage.records(dataset, .aiConversations, id: expected.active.id).first == expected.active.source,
            try conversationMessages(dataset, expected.active.id) == expected.messages
        else { throw LedgerFailure.sourceChanged }
    }

    private func titleFromQuestion(_ question: String) -> String {
        let compact = question.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard compact.utf16.count > 24 else { return compact }
        var prefix = ""
        for character in compact {
            guard prefix.utf16.count + character.utf16.count <= 24 else { break }
            prefix.append(character)
        }
        return prefix + "…"
    }

    /// The caller checks connectivity, API configuration and consent before sending.
    /// This method only writes the local question. Streaming text stays in memory.
    public func beginAssistantTurn(
        _ input: AssistantTurn.Input, in history: AssistantHistory, at time: Int64
    ) throws -> AssistantTurn {
        guard time > 0, time < Int64.max else { throw LedgerFailure.invalidRecord }
        return try storage.transaction {
            try checkAssistantHistory(history)
            let dataset = history.dataset
            var conversation = history.active
            guard try selectedConversationID(dataset) == conversation.id else { throw LedgerFailure.sourceChanged }
            func message(_ role: AssistantMessage.Role, _ content: String, _ when: Int64) -> AssistantMessage {
                let id = UUID().uuidString.lowercased()
                let values: Fields = [
                    "id": .string(id), "conversationId": .string(conversation.id),
                    "role": .string(role.rawValue), "content": .string(content),
                    "status": .string(role == .user ? "complete" : "streaming"),
                    "createdAt": .number(Decimal(when)),
                ]
                return AssistantMessage(source: SourceRecord(id: id, value: values))
            }
            switch input {
            case .question(let raw):
                let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !question.isEmpty else { throw LedgerFailure.invalidRecord }
                if !history.messages.contains(where: { $0.role == .user }) {
                    conversation = conversation.updating([
                        "title": .string(titleFromQuestion(question)), "updatedAt": .number(Decimal(time)),
                    ])
                    try storage.save(dataset, .aiConversations, conversation.source)
                }
                let user = message(.user, question, time)
                try storage.save(dataset, .aiMessages, user.source)
                let snapshot = AssistantHistory(
                    dataset: dataset, conversations: try conversationList(dataset), active: conversation,
                    messages: try conversationMessages(dataset, conversation.id))
                return AssistantTurn(
                    snapshot: snapshot, context: history.messages + [user],
                    reply: message(.assistant, "", time + 1), replacing: nil)
            case .retry(let id):
                guard let index = history.messages.firstIndex(where: { $0.id == id && $0.role == .assistant }),
                    history.messages[index].status != .streaming
                else { throw LedgerFailure.invalidRecord }
                // Use only the original prefix as model context. Keep the previous reply
                // on disk until its replacement is committed, including on interruption.
                return AssistantTurn(
                    snapshot: history, context: Array(history.messages[..<index]),
                    reply: message(.assistant, "", time), replacing: id)
            }
        }
    }

    /// A late reply cannot recreate a removed conversation, target another dataset,
    /// switch the user's current conversation, or overwrite a different reply.
    @discardableResult public func finishAssistantTurn(
        _ turn: AssistantTurn, result: AssistantTurn.Result, at time: Int64
    ) throws -> AssistantMessage {
        guard time > 0 else { throw LedgerFailure.invalidRecord }
        return try storage.transaction {
            let expected = turn.snapshot
            try checkAssistantHistory(expected)
            let dataset = expected.dataset
            var value = turn.reply.source.value
            switch result {
            case .complete(let text, let traces):
                value["content"] = .string(text)
                value["status"] = .string("complete")
                value["queryTraces"] = .array(traces.map { .object($0.fields) })
                let updated = expected.active.updating(["updatedAt": .number(Decimal(time))])
                try storage.save(dataset, .aiConversations, updated.source)
            case .cancelled(let partial):
                value["content"] = .string(partial.isEmpty ? "已停止生成" : partial)
                value["status"] = .string("cancelled")
            case .error(let reason):
                value["content"] = .string(reason.isEmpty ? "AI 查询失败，请重试" : reason)
                value["status"] = .string("error")
            }
            if let id = turn.replacing { try deleteAssistantMessage(dataset, id: id) }
            let saved = SourceRecord(id: turn.reply.id, value: value)
            try storage.save(dataset, .aiMessages, saved)
            return AssistantMessage(source: saved)
        }
    }

    /// Optional summary completion must refer to the same visible conversation
    /// and a completed message that still exists.
    public func saveAssistantSummary(
        _ text: String, through messageID: String, in history: AssistantHistory
    ) throws {
        guard !text.isEmpty, text.utf16.count <= 2_000,
            history.messages.contains(where: { $0.id == messageID && $0.status == .complete })
        else { throw LedgerFailure.invalidRecord }
        try storage.transaction {
            try checkAssistantHistory(history)
            guard try selectedConversationID(history.dataset) == history.active.id else {
                throw LedgerFailure.sourceChanged
            }
            let updated = history.active.updating([
                "contextSummary": .string(text), "summarizedThroughMessageId": .string(messageID),
            ])
            try storage.save(history.dataset, .aiConversations, updated.source)
        }
    }
}
