import Foundation

public struct AssistantAccess: Equatable, Sendable {
    public let configured: Bool
    public let consented: Bool
    public let model: String
    public var modelName: String { model == "deepseek-v4-pro" ? "DeepSeek V4 Pro" : "DeepSeek V4 Flash" }
    let revision: Int64
    let dataset: String

    init(_ config: Fields, dataset: String) {
        self.dataset = dataset
        revision = config.updated
        configured = !config.text("apiKey").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        consented = (config["dataConsentAt"]?.millis ?? 0) > 0
        model = config.text("model") == "deepseek-v4-pro" ? "deepseek-v4-pro" : "deepseek-v4-flash"
    }
}

struct AssistantClient: Sendable {
    let key: String
    let model: String

    static func error(_ status: Int) -> AssistantFailure {
        switch status {
        case 401: return AssistantFailure("DeepSeek API Key 无效，请在“设置 → AI 助手”中重新填写")
        case 402: return AssistantFailure("DeepSeek 账户余额不足，请充值后重试")
        case 429: return AssistantFailure("DeepSeek 请求过于频繁，请稍后再试")
        case 500...: return AssistantFailure("DeepSeek 服务暂时不可用，请稍后再试")
        default: return AssistantFailure("DeepSeek 请求失败（\(status)）")
        }
    }

    private func request(_ body: Fields, client: URLSession) async throws -> URLSession.AsyncBytes {
        guard let url = URL(string: "https://api.deepseek.com/chat/completions") else {
            throw LedgerFailure.invalidRecord
        }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try canonical(body)
        for attempt in 0...1 {
            try Task.checkCancellation()
            let (stream, response) = try await client.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return stream }
            stream.task.cancel()
            if attempt == 0 && (status == 429 || status >= 500) {
                try await Task.sleep(for: .milliseconds(700))
                continue
            }
            throw Self.error(status)
        }
        throw LedgerFailure.unavailable
    }

    func complete(messages: [Fields], tools: LedgerValue? = nil, maxTokens: Int? = nil) async throws
        -> AssistantStream
    {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 180
        let client = URLSession(configuration: config, delegate: NoImageRedirect(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        var body: Fields = [
            "model": .string(model), "messages": .records(messages), "stream": .bool(maxTokens == nil),
        ]
        if let tools {
            body["tools"] = tools
            body["tool_choice"] = .string("auto")
        }
        if let maxTokens { body["max_tokens"] = .count(maxTokens) }
        let bytes = try await request(body, client: client)
        var result = AssistantStream()
        if maxTokens != nil {
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 2_000_000 else { throw LedgerFailure.invalidRecord }
                data.append(byte)
            }
            let response = try JSONDecoder().decode(Fields.self, from: data)
            result.content = response.list("choices").first?["message"]?.object?.text("content") ?? ""
        } else {
            var length = 0
            for try await line in bytes.lines {
                try Task.checkCancellation()
                length += line.utf8.count
                guard length < 8_000_000 else { throw LedgerFailure.invalidRecord }
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" {
                    result.ended = true
                    break
                }
                if !payload.isEmpty { try result.append(Data(payload.utf8)) }
            }
            guard result.ended else { throw AssistantFailure("DeepSeek 响应中断，请重试") }
        }
        try Task.checkCancellation()
        result.content = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}

struct AssistantStream: Sendable {
    struct Call: Sendable {
        var id = "", name = "", arguments = ""
        var fields: Fields {
            [
                "id": .string(id), "type": .string("function"),
                "function": .object(["name": .string(name), "arguments": .string(arguments)]),
            ]
        }
    }
    var content = ""
    var ended = false
    private var parts: [Int64: Call] = [:]
    var calls: [Call] { parts.keys.sorted().compactMap { parts[$0] } }
    mutating func append(_ payload: Data) throws {
        let fields = try JSONDecoder().decode(Fields.self, from: payload)
        if fields["error"] != nil { throw AssistantFailure("DeepSeek 请求失败，请重试") }
        guard let choice = fields.list("choices").first else { return }
        if choice["finish_reason"]?.string != nil { ended = true }
        guard let delta = choice["delta"]?.object else { return }
        content += delta.text("content")
        for chunk in delta.list("tool_calls") {
            let index = chunk["index"]?.millis ?? 0
            let function = chunk["function"]?.object ?? [:]
            parts[index, default: Call()].id += chunk.text("id")
            parts[index, default: Call()].name += function.text("name")
            parts[index, default: Call()].arguments += function.text("arguments")
        }
    }
}

extension LedgerDatabase {
    public func assistantAccess() throws -> AssistantAccess {
        try AssistantAccess(localSettings()["aiConfig"]?.object ?? [:], dataset: activeID())
    }

    public func acceptAssistantConsent(_ access: AssistantAccess, at time: Int64) throws -> AssistantAccess {
        let dataset = try activeID()
        guard access.configured, try assistantAccess() == access, time > 0 else {
            throw LedgerFailure.sourceChanged
        }
        var values = try localSettings()["aiConfig"]?.object ?? [:]
        values["id"] = .string("main")
        values["provider"] = .string("deepseek")
        values["model"] = .string(access.model)
        values["dataConsentAt"] = .number(Decimal(time))
        values["updatedAt"] = .number(Decimal(time))
        let edit = LocalEdit(.settings, id: "main", changes: ["aiConfig": .object(values)])
        try storage.transaction {
            try writeValidated([edit], dataset: dataset, time: time)
            try storage.save(dataset, .aiConfig, SourceRecord(id: "main", value: values))
        }
        return try assistantAccess()
    }

    func assistantClient(_ expected: AssistantAccess, needsConsent: Bool = true) throws -> AssistantClient {
        try Task.checkCancellation()
        let config = try localSettings()["aiConfig"]?.object ?? [:]
        guard try AssistantAccess(config, dataset: activeID()) == expected, expected.configured,
            !needsConsent || expected.consented
        else { throw LedgerFailure.sourceChanged }
        return AssistantClient(
            key: config.text("apiKey").trimmingCharacters(in: .whitespacesAndNewlines), model: expected.model)
    }
}
