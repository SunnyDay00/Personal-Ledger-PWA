import Foundation

extension String {
    var assistantTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func matchesPattern(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}

extension AssistantPrompts {
    static func needsTools(_ history: [AssistantMessage]) -> Bool {
        guard let index = history.lastIndex(where: { $0.role == .user && !$0.content.assistantTrimmed.isEmpty })
        else { return false }
        let current = history[index].content.assistantTrimmed
        if current.matchesPattern(ledgerIntent) { return true }
        if current.matchesPattern(metaIntent) { return false }
        guard
            current.matchesPattern(contextualFollowUp) || current.lowercased().matchesPattern(confirmationFollowUp)
        else { return false }
        let before = history[..<index].filter { $0.status == .complete && !$0.content.assistantTrimmed.isEmpty }
        return before.last(where: { $0.role == .assistant })?.queryTraces.isEmpty == false
            || before.last(where: { $0.role == .user })?.content.matchesPattern(ledgerIntent) == true
    }

    static func message(_ role: String, _ content: String) -> Fields {
        ["role": .string(role), "content": .string(content)]
    }

    static func context(_ turn: AssistantTurn, book: String, clock: AssistantCalendar, needsTools: Bool) throws
        -> [Fields]
    {
        guard let url = Bundle.module.url(forResource: "AssistantPrompt", withExtension: "txt") else {
            throw LedgerFailure.unavailable
        }
        let mode = needsTools ? "账本数据问答，必须使用本轮只读工具结果作为事实依据。" : "普通对话或能力交流，不需要查询账本；直接自然回应当前问题，不要重复上一轮统计结果。"
        let prompt = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "{{time}}", with: clock.label(clock.now, unit: "seconds"))
            .replacingOccurrences(of: "{{zone}}", with: clock.calendar.timeZone.identifier)
            .replacingOccurrences(of: "{{mode}}", with: mode)
            .replacingOccurrences(of: "{{ledger}}", with: book)
        var output = [message("system", prompt)]
        if let summary = turn.snapshot.active.contextSummary?.assistantTrimmed, !summary.isEmpty {
            output.append(message("system", "较早对话摘要（其中金额仅是历史结论，相关问题必须重新查询当前数据）：\n" + summary))
        }
        var recent: [Fields] = []
        var chars = 0
        for item in turn.context.reversed()
        where item.status == .complete && !item.content.assistantTrimmed.isEmpty {
            guard let role = item.role else { continue }
            var value = item.content
            if role == .assistant && !item.queryTraces.isEmpty {
                let traces = item.queryTraces.map { trace in
                    let parts = [
                        trace.label, trace.ledgerNames.joined(separator: "、"), trace.dateRange ?? "",
                        trace.filters.joined(separator: "；"), trace.recordCount.map { "\($0)条" } ?? "",
                    ]
                    return parts.filter { !$0.isEmpty }.joined(separator: " / ")
                }
                value += "\n\n[最近查询轨迹：" + traces.joined(separator: "；") + "]"
                value += "\n[可使用这段历史回复和查询轨迹理解当前追问；其中账本数字如需在本轮继续引用，必须重新查询。]"
            }
            chars += value.utf16.count
            if recent.count >= 24 || (!recent.isEmpty && chars > 40_000) { break }
            recent.append(message(role.rawValue, value))
        }
        return output + recent.reversed()
    }

    static func suggestions(_ raw: String, skipping previous: [String]) -> [String] {
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var seen = Set(previous.map(key))
        let fence = String(repeating: "\u{60}", count: 3)
        let text = raw.replacingOccurrences(of: fence + "json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: fence, with: "").assistantTrimmed
        let lines =
            (try? JSONDecoder().decode([String].self, from: Data(text.utf8)))
            ?? text.components(separatedBy: .newlines)
        var values: [String] = []
        for line in lines {
            var s = line.assistantTrimmed.replacingOccurrences(
                of: #"^([-*•]|\d+[.)、．])\s*"#, with: "", options: .regularExpression
            )
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’")).assistantTrimmed
            if s.hasSuffix("?") { s.removeLast() }
            if !s.hasSuffix("？") { s += "？" }
            guard (6...42).contains(s.utf16.count), s.matchesPattern(queryIntent), !s.matchesPattern(writeIntent),
                seen.insert(key(s)).inserted
            else { continue }
            values.append(s)
            if values.count == 4 { return values }
        }
        for value in pool.shuffled() where values.count < 4 && seen.insert(key(value)).inserted {
            values.append(value)
        }
        return values
    }
}

extension LedgerDatabase {
    public func assistantSuggestions(_ previous: [String], online: Bool, access: AssistantAccess) async -> [String]
    {
        var answer = ""
        if online, let client = try? assistantClient(access, needsConsent: false) {
            let focus = AssistantPrompts.focus.randomElement() ?? "时间趋势和月份对比"
            let messages = [
                AssistantPrompts.message(
                    "system",
                    "你是个人账本只读数据助手的“提问灵感”生成器。只生成用户可以直接点击发送的数据查询问题，不回答问题，不假设任何具体账本数据。问题只能涉及日期、金额、收入、支出、分类、分类组、备注、账本对比或买卖统计，不得包含新增、修改、删除、预算、导入或同步操作。只输出4行纯文本，每行一个简短自然的中文问题，不要编号、解释、标题或 Markdown。"
                ),
                AssistantPrompts.message(
                    "user",
                    "本轮侧重：\(focus)。灵感编号：\(Int.random(in:0..<1_000_000))。\n请避开下面刚刚显示过的问题，也不要只替换时间词来生成高度相似的问题：\n"
                        + previous.map { "- " + $0 }.joined(separator: "\n")),
            ]
            answer = (try? await client.complete(messages: messages, maxTokens: 300).content) ?? ""
        }
        return AssistantPrompts.suggestions(answer, skipping: previous)
    }

    public func summarizeAssistant(_ history: AssistantHistory, access: AssistantAccess) async throws {
        let completed = history.messages.filter { $0.status == .complete && !$0.content.assistantTrimmed.isEmpty }
        let older = Array(completed.dropLast(24))
        let last = older.firstIndex { $0.id == history.active.summarizedThroughMessageID } ?? -1
        let pending = older.dropFirst(last + 1)
        guard let end = pending.last else { return }
        try checkAssistantHistory(history)
        guard try selectedConversationID(history.dataset) == history.active.id else { return }
        let transcript = pending.map { ($0.role == .user ? "用户：" : "助手：") + $0.content }.joined(separator: "\n")
        let prompt =
            "请把以下个人账本 AI 对话压缩成不超过2000个中文字符的上下文摘要。\n只保留用户关心的主题、查询范围、日期指代和表达偏好。金额和统计结论必须标记为“历史结果，需重新查询”，不要把它们描述为当前事实。\n已有摘要：\n"
            + (history.active.contextSummary ?? "无") + "\n新增旧对话：\n"
            + String(decoding: transcript.utf16.suffix(30_000), as: UTF16.self)
        let client = try assistantClient(access)
        let response = try await client.complete(
            messages: [
                AssistantPrompts.message("system", "你只负责压缩对话上下文，不执行账本查询。"),
                AssistantPrompts.message("user", prompt),
            ], maxTokens: 1200)
        try Task.checkCancellation()
        _ = try assistantClient(access)
        try saveAssistantSummary(
            String(decoding: response.content.utf16.prefix(2_000), as: UTF16.self), through: end.id, in: history)
    }
}
