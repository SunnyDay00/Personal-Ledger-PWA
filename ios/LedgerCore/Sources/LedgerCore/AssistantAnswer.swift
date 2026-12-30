import Foundation

extension AssistantTrace {
    init(query: Fields) {
        var values: Fields = [:]
        for (name, key) in [
            "tool": "tool", "label": "label", "ledger_names": "ledgerNames", "date_range": "dateRange",
            "filters": "filters", "record_count": "recordCount", "truncated": "truncated",
        ] {
            values[key] = query[name]
        }
        self.init(fields: values)
    }
}

struct AssistantEvidence {
    var results: [Fields] = []
    var failure: String?
    var traces: [AssistantTrace] {
        results.compactMap { $0["trace"]?.object.map { AssistantTrace(query: $0) } }
    }
    func tool(_ name: String) -> [Fields] { results.filter { $0["trace"]?.object?.text("tool") == name } }

    func conflict(_ content: String, required: Bool) -> String? {
        if required && results.isEmpty { return "本轮尚未取得任何成功的本地查询结果" }
        let details = tool("find_transactions")
        let matches = details.flatMap { $0.list("rows") }
        if matches.isEmpty && !details.isEmpty && !content.matchesPattern(#"没有找到|未找到|没有符合|不存在|无法确认|0\s*(?:笔|条|次)"#)
        {
            return "明细查询结果为 0，回答却没有明确说明未找到"
        }
        let lines = content.components(separatedBy: .newlines)
        func cells(_ line: String) -> [String] {
            line.assistantTrimmed.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                .components(separatedBy: "|").map { $0.filter { !"*_\u{60}".contains($0) }.assistantTrimmed }
        }
        for i in lines.indices.dropLast()
        where lines[i].contains("|") && lines[i + 1].matchesPattern(#"^\s*\|?[\s:|-]+\|?\s*$"#) {
            let headers = cells(lines[i])
            guard headers.contains(where: { $0.matchesPattern("备注|商品|项目|交易|明细") }) else { continue }
            if matches.isEmpty { return "回答列出了单笔明细，但本轮没有匹配成功的明细查询证据" }
            let evidence = String(decoding: (try? canonical(matches)) ?? Data(), as: UTF8.self)
            for line in lines.dropFirst(i + 2).prefix(while: { $0.contains("|") }) {
                for (header, cell) in zip(headers, cells(line)) where header.matchesPattern("备注|分类|账本|商品|项目") {
                    if !["", "-", "—", "无", "未知", "未分组"].contains(cell) && !evidence.contains(cell) {
                        return "明细表包含工具结果中不存在的内容“\(cell)”"
                    }
                }
            }
        }
        return nil
    }

    func fallback() -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        func money(_ value: LedgerValue?) -> String {
            String(format: "¥%.2f", NSDecimalNumber(decimal: value?.number ?? 0).doubleValue)
        }
        if let found = tool("find_transactions").last {
            let items = found.list("rows")
            guard !items.isEmpty else { return "本地只读查询没有找到符合条件的交易记录。为避免编造，我不会推断不存在的日期、金额或备注。" }
            let notes = items.contains { !$0.text("note").isEmpty }
            var lines = [
                "我重新查了当前账本，共找到 \(found["total_matches"]?.millis ?? 0) 条匹配记录：\n",
                notes ? "| 日期 | 分类 | 金额 | 备注 |\n|---|---|---:|---|" : "| 日期 | 分类 | 金额 |\n|---|---|---:|",
            ]
            for item in items.prefix(20) {
                let values = ["date", "category", "display_amount"] + (notes ? ["note"] : [])
                lines.append("| " + values.map { escape(item.text($0, "—")) }.joined(separator: " | ") + " |")
            }
            if items.count > 20 || found["truncated"]?.flag == true {
                lines.append("\n结果较多，当前只展示部分记录；可以缩小查询范围后继续看。")
            }
            return lines.joined(separator: "\n")
        }
        if let report = tool("aggregate_transactions").last, let total = report["total"]?.object {
            let trace = report["trace"]?.object ?? [:]
            let group = trace.text("label").split(separator: "（").last?.dropLast() ?? ""
            let titles = [
                "day": "日期", "week": "周", "month": "月份", "year": "年份", "ledger": "账本", "type": "类型",
                "category": "分类", "category_group": "分类组",
            ]
            let rows = report.list("groups")
            var lines = ["记录数：\(total["count"]?.millis ?? 0) 条"]
            if let title = titles[String(group)], !rows.isEmpty {
                let hasIncome = rows.contains { ($0["income_cny"]?.number ?? 0) > 0 }
                let hasExpense = rows.contains { ($0["expense_cny"]?.number ?? 0) > 0 }
                let (key, heading) =
                    hasIncome == hasExpense
                    ? ("amount_cny", "金额") : hasIncome ? ("income_cny", "收入") : ("expense_cny", "支出")
                lines.append(trace.text("date_range") + "\n")
                lines.append("| \(title) | 笔数 | \(heading) |\n|---|---:|---:|")
                for item in rows.prefix(20) {
                    lines.append(
                        "| \(escape(item.text("label"))) | \(item["count"]?.millis ?? 0) | \(money(item[key])) |")
                }
                lines.append("")
                if rows.count > 20 { lines.append("分组较多，当前仅展示前 20 项。") }
            }
            if total["amount_cny"]?.number != nil { lines.append("合计：" + money(total["amount_cny"])) }
            for (title, key) in [("收入", "income_cny"), ("支出", "expense_cny"), ("收支差额", "net_cny")] {
                lines.append(title + "：" + money(total[key]))
            }
            return lines.joined(separator: "\n")
        }
        if let failure { return "本地查询失败：" + failure }
        return "本轮没有取得可核实的本地查询结果，因此不提供可能失真的数据结论。"
    }

    mutating func process(_ call: AssistantStream.Call, catalog: AssistantCatalog) throws -> Fields {
        let value: String
        do {
            let raw = call.arguments.assistantTrimmed
            guard let args = try? JSONDecoder().decode(Fields.self, from: Data((raw.isEmpty ? "{}" : raw).utf8))
            else { throw AssistantFailure("AI 返回了无法解析的工具参数") }
            let output = try catalog.execute(call.name, args)
            let serialized = String(decoding: try canonical(output), as: UTF8.self)
            guard serialized.utf16.count <= 50_000 else {
                throw AssistantFailure("工具结果过大，已拒绝发送。请缩小日期、账本或分类范围后重试。")
            }
            results.append(output)
            value = serialized
        } catch {
            let message = (error as? AssistantFailure)?.message ?? "本地查询失败"
            failure = message
            value = String(decoding: try canonical(["error": message]), as: UTF8.self)
        }
        return ["role": .string("tool"), "tool_call_id": .string(call.id), "content": .string(value)]
    }
}

extension LedgerDatabase {
    public func answerAssistant(_ turn: AssistantTurn, access: AssistantAccess) async throws
        -> AssistantTurn.Result
    {
        try checkAssistantHistory(turn.snapshot)
        let id = turn.snapshot.active.defaultLedgerID
        let needsTools = AssistantPrompts.needsTools(turn.context)
        let clock = AssistantCalendar()
        let title = try rows(.ledgers).first { !$0.deleted && $0.text("id") == id }?.text("name") ?? "已删除账本"
        var messages = try AssistantPrompts.context(turn, book: title, clock: clock, needsTools: needsTools)
        var tools: LedgerValue?
        if needsTools {
            guard let url = Bundle.module.url(forResource: "AssistantTools", withExtension: "json") else {
                throw LedgerFailure.unavailable
            }
            tools = try JSONDecoder().decode(LedgerValue.self, from: Data(contentsOf: url))
        }
        var evidence = AssistantEvidence()
        var catalog: AssistantCatalog?
        var totalCalls = 0
        var retried = false
        for round in 0..<5 {
            let client = try assistantClient(access)
            try checkAssistantHistory(turn.snapshot)
            let response = try await client.complete(messages: messages, tools: tools)
            try Task.checkCancellation()
            _ = try assistantClient(access)
            try checkAssistantHistory(turn.snapshot)
            if response.calls.isEmpty {
                guard !response.content.isEmpty else { throw AssistantFailure("DeepSeek 没有返回可显示的内容，请重试") }
                if let reason = evidence.conflict(response.content, required: needsTools) {
                    if retried || round == 4 { return .complete(evidence.fallback(), traces: evidence.traces) }
                    retried = true
                    messages.append(
                        AssistantPrompts.message(
                            "system", "上一版回答存在明确的事实冲突：\(reason)。请保持自然对话语气，只修正冲突的数据部分；证据不足时继续调用工具，不要退化成固定查询模板。"))
                    continue
                }
                return .complete(response.content, traces: evidence.traces)
            }
            totalCalls += response.calls.count
            guard needsTools, totalCalls <= 8 else { throw AssistantFailure("本次问题需要的查询步骤过多，请缩小范围后重试") }
            if catalog == nil { catalog = try assistantCatalog(defaultID: id, clock: clock) }
            guard let snapshot = catalog else { throw LedgerFailure.unavailable }
            messages.append([
                "role": .string("assistant"),
                "content": response.content.isEmpty ? .null : .string(response.content),
                "tool_calls": .records(response.calls.map(\.fields)),
            ])
            for call in response.calls {
                try Task.checkCancellation()
                messages.append(try evidence.process(call, catalog: snapshot))
            }
        }
        throw AssistantFailure("AI 未能在限定步骤内完成查询，请换一种更具体的问法")
    }
}
