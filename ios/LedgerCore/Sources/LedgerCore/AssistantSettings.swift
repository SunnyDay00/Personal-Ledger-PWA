import Foundation

public enum AssistantChoice: String, CaseIterable, Sendable {
    case flash = "deepseek-v4-flash"
    case pro = "deepseek-v4-pro"
    public var name: String {
        switch self {
        case .flash: "DeepSeek V4 Flash"
        case .pro: "DeepSeek V4 Pro"
        }
    }
    public var detail: String {
        switch self {
        case .flash: "响应更快，适合日常查询与统计"
        case .pro: "能力更强，适合复杂分析与长对话"
        }
    }
}

/// Kept by the open settings editor only. The home and chat models use the
/// credential-free AssistantAccess instead. Never log the stored or draft key.
public struct AssistantConfiguration: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let endpoint = "https://api.deepseek.com"
    public let choice: AssistantChoice
    public let key: String
    public let consentAt: Int64?
    let revision: Int64
    let dataset: String
    public var description: String { "AssistantConfiguration(\(choice.rawValue))" }
    public var debugDescription: String { description }

    init(_ fields: Fields, dataset: String) {
        self.dataset = dataset
        choice = AssistantChoice(rawValue: fields.text("model")) ?? .flash
        key = fields.text("apiKey").trimmingCharacters(in: .whitespacesAndNewlines)
        let consent = fields["dataConsentAt"]?.millis ?? 0
        consentAt = consent > 0 ? consent : nil
        revision = max(0, fields.updated)
    }

    public enum Change: Sendable {
        case model(AssistantChoice)
        case saveKey(String, consent: Bool)
        case removeKey
    }

    fileprivate func changing(_ change: Change, at time: Int64) throws -> Fields {
        guard time > 0, revision < Int64.max else { throw LedgerFailure.invalidRecord }
        var model = choice
        var secret = key
        var consent = consentAt
        switch change {
        case .model(let value):
            model = value
        case .saveKey(let value, let accepted):
            secret = try Self.normalized(value)
            if consent == nil {
                guard accepted else { throw AssistantFailure("请先确认 AI 查询的数据发送范围") }
                consent = time
            }
        case .removeKey:
            secret = ""
            consent = nil
        }
        var config: Fields = [
            "id": .string("main"), "provider": .string("deepseek"), "model": .string(model.rawValue),
            "apiKey": .string(secret), "updatedAt": .number(Decimal(max(time, revision + 1))),
        ]
        if let consent { config["dataConsentAt"] = .number(Decimal(consent)) }
        return config
    }

    fileprivate static func normalized(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AssistantFailure("请输入 DeepSeek API Key") }
        guard key.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AssistantFailure("请检查 API Key 格式")
        }
        return key
    }
}

extension LedgerDatabase {
    /// Called inside the existing pull/backup transaction. A later change to
    /// another preference on a second device must not undo a key deletion.
    func reconcileAssistantConfiguration(_ incoming: inout Fields, current: Fields, dataset: String) throws {
        guard let remote = incoming["aiConfig"] else {
            incoming["aiConfig"] = current["aiConfig"]
            return
        }
        guard remote == .null || remote.object != nil else { throw LedgerFailure.invalidRecord }
        let local = current["aiConfig"]?.object
        let localTime = local?.updated ?? 0
        let remoteTime = remote.object?.updated ?? 0
        if let local, localTime > 0,
            localTime > remoteTime || (localTime == remoteTime && local["apiKey"] == .string(""))
        {
            incoming["aiConfig"] = .object(local)
            return
        }
        let mirror = remote.object ?? ["id": .string("main"), "apiKey": .string("")]
        try storage.save(dataset, .aiConfig, SourceRecord(id: "main", value: mirror))
    }

    public func assistantConfiguration() throws -> AssistantConfiguration {
        let dataset = try activeID()
        let settings = try rawSettings(dataset)
        if let saved = settings["aiConfig"] {
            if saved == .null { return AssistantConfiguration([:], dataset: dataset) }
            guard let fields = saved.object else { throw LedgerFailure.invalidRecord }
            return AssistantConfiguration(fields, dataset: dataset)
        }
        let legacy = try storage.records(dataset, .aiConfig, id: "main").first?.value ?? [:]
        return AssistantConfiguration(legacy, dataset: dataset)
    }

    /// A model tap never sees the text field. Deleting leaves an explicit
    /// empty key in both copies so legacy fallback cannot resurrect it.
    public func changeAssistantConfiguration(
        _ change: AssistantConfiguration.Change, replacing original: AssistantConfiguration, at time: Int64
    ) throws -> AssistantConfiguration {
        try Task.checkCancellation()
        guard try assistantConfiguration() == original else { throw LedgerFailure.sourceChanged }
        let values = try original.changing(change, at: time)
        let edit = LocalEdit(.settings, id: "main", changes: ["aiConfig": .object(values)])
        try storage.transaction {
            try writeValidated([edit], dataset: original.dataset, time: time)
            try storage.save(original.dataset, .aiConfig, SourceRecord(id: "main", value: values))
        }
        return AssistantConfiguration(values, dataset: original.dataset)
    }

    /// Only an explicit connection test calls this endpoint. No settings write,
    /// completion request, account token, cookies, conversation or ledger content.
    public func testAssistantConnection(key: String, choice: AssistantChoice) async throws {
        let secret = try AssistantConfiguration.normalized(key)
        guard let url = URL(string: AssistantConfiguration.endpoint + "/models") else {
            throw LedgerFailure.invalidRecord
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        try Task.checkCancellation()
        let response = try await transfer(request)
        try Task.checkCancellation()
        guard response.ok else { throw AssistantClient.error(response.status) }
        struct Models: Decodable {
            struct Model: Decodable { let id: String? }
            let data: [Model]?
        }
        let reply = try JSONDecoder().decode(Models.self, from: response.data)
        guard reply.data?.contains(where: { $0.id == choice.rawValue }) == true else {
            throw AssistantFailure("连接成功，但账户当前不可用模型 \(choice.rawValue)")
        }
    }
}
