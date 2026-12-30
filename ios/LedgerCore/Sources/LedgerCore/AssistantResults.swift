import Foundation

private struct Amounts {
    var count = 0, tradingCount = 0
    var income = Decimal.zero, expense = Decimal.zero, buy = Decimal.zero, sell = Decimal.zero
    var total: Decimal { income + expense + buy + sell }
    var mixed: Bool { tradingCount > 0 && tradingCount < count }

    mutating func add(_ row: Fields, book: Fields) {
        count += 1
        switch row.kind(in: book) {
        case "buy":
            tradingCount += 1
            buy += row.amountCNY
        case "sell":
            tradingCount += 1
            sell += row.amountCNY
        case "income": income += row.amountCNY
        default: expense += row.amountCNY
        }
    }

    var accounting: Fields {
        [
            "count": .count(count - tradingCount), "income_cny": .yuan(income), "expense_cny": .yuan(expense),
            "net_cny": .yuan(income - expense),
        ]
    }

    func summary(hideMixed: Bool = false) -> Fields {
        var value = accounting
        value["count"] = .count(count)
        value["amount_cny"] = mixed && hideMixed ? .null : .yuan(total)
        value["average_cny"] = mixed && hideMixed ? .null : .yuan(count == 0 ? 0 : total / Decimal(count))
        return value
    }
}

extension AssistantQuery {
    private func trace(_ tool: String, _ label: String, truncated: Bool = false) -> LedgerValue {
        var result: Fields = [
            "tool": .string(tool), "label": .string(label),
            "ledger_names": .strings(books.map { $0.text("name") }),
            "date_range": .string(period), "filters": .strings(labels), "truncated": .bool(truncated),
        ]
        if tool != "get_ledger_catalog" { result["record_count"] = .count(rows.count) }
        return .object(result)
    }

    private func presentation(_ amount: Decimal, _ book: Fields) -> Fields {
        let money = LedgerDisplayMoney(book: book, rates: data.rates)
        return [
            "amount_cny": .yuan(amount), "display_amount": .string(money(amount)),
            "display_currency": .string(book.text("displayCurrency", "CNY")),
        ]
    }

    func directory() -> Fields {
        let items: [Fields] = books.map { book in
            let id = book.text("id")
            let names = categories.filter { $0.text("ledgerId") == id && !$0.deleted }.map { $0.text("name") }
            let grouped: [Fields] = groups.filter { $0.text("ledgerId") == id }.map { group in
                let members =
                    group["categoryIds"]?.array?.compactMap { byCategory[$0.string ?? ""]?["name"]?.string } ?? []
                return ["name": .string(group.text("name")), "categories": .strings(members)]
            }
            return [
                "name": .string(book.text("name")), "type": .string(book.tradeBook ? "trading" : "accounting"),
                "display_currency": .string(book.text("displayCurrency", "CNY")),
                "categories": .strings(names), "category_groups": .records(grouped),
            ]
        }
        return ["trace": trace("get_ledger_catalog", "读取账本与分类目录"), "ledgers": .records(items)]
    }

    func details(_ args: Fields) -> Fields {
        let byDate = args.text("order_by") == "date"
        let ascending = args.text("order_direction") == "asc"
        let limit = args["limit"]?.number ?? 10
        let size = NSDecimalNumber(decimal: min(50, max(1, limit == 0 ? 10 : limit))).intValue
        let sorted = rows.sorted { lhs, rhs in
            if byDate { return ascending ? lhs.queryDate < rhs.queryDate : lhs.queryDate > rhs.queryDate }
            return ascending ? lhs.amountCNY < rhs.amountCNY : lhs.amountCNY > rhs.amountCNY
        }
        let output: [Fields] = sorted.prefix(size).map { row in
            let book = byBook[row.text("ledgerId")] ?? [:]
            let cat = row.text("categoryId")
            let name = byCategory[cat].map { $0.text("name") + ($0.deleted ? "（已删除）" : "") } ?? "未知分类"
            var details = presentation(row.amountCNY, book)
            details["id"] = row["id"]
            details["ledger"] = .string(book.text("name", "未知账本"))
            details["date"] = .string(
                data.clock.label(Date(timeIntervalSince1970: Double(row.queryDate) / 1000), unit: "time"))
            details["kind"] = .string(row.kind(in: book))
            details["category"] = .string(name)
            details["category_group"] = .string(firstGroup[cat]?.text("name") ?? "未分组")
            if let amount = row["originalAmount"]?.number { details["original_amount"] = .number(amount) }
            if let code = row["currencyCode"]?.string { details["original_currency"] = .string(code) }
            if args["include_notes"] == .bool(true) || !args.text("note_keyword").isEmpty {
                details["note"] = .string(row.text("note"))
            }
            return details
        }
        let truncated = rows.count > size
        var values: Fields = [
            "trace": trace("find_transactions", "查询交易明细", truncated: truncated),
            "total_matches": .count(rows.count), "returned": .count(output.count),
            "truncated": .bool(truncated), "rows": .records(output),
        ]
        if !byDate, let top = sorted.first?.amountCNY {
            values["tie_count_at_top"] = .count(sorted.filter { $0.amountCNY == top }.count)
        }
        return values
    }

    func aggregate(_ args: Fields) -> Fields {
        let units = ["day", "week", "month", "year"]
        let allowed = units + ["ledger", "type", "category", "category_group"]
        let group = allowed.contains(args.text("group_by")) ? args.text("group_by") : "none"
        var totals = Amounts()
        var amounts: [String: Amounts] = [:]
        var order: [String] = []
        var perLedger: [String: Amounts] = [:]
        for row in rows {
            let ledger = row.text("ledgerId")
            let book = byBook[ledger] ?? [:]
            let cat = row.text("categoryId")
            let label: String
            switch group {
            case "ledger": label = book.text("name", "未知账本")
            case "type": label = row.kind(in: book)
            case "category": label = byCategory[cat]?.text("name") ?? "未知分类"
            case "category_group": label = firstGroup[cat]?.text("name") ?? "未分组"
            case "none": label = "总计"
            default:
                label = data.clock.label(Date(timeIntervalSince1970: Double(row.queryDate) / 1000), unit: group)
            }
            if amounts[label] == nil { order.append(label) }
            totals.add(row, book: book)
            perLedger[ledger, default: Amounts()].add(row, book: book)
            amounts[label, default: Amounts()].add(row, book: book)
        }
        if units.contains(group) {
            order.sort()
        } else {
            order.sort { (amounts[$0]?.total ?? 0) > (amounts[$1]?.total ?? 0) }
        }
        let grouped: [Fields] = order.prefix(100).map { label in
            var values = amounts[label]?.summary() ?? [:]
            values["label"] = .string(label)
            return values
        }
        let byLedger: [Fields] = books.map { book in
            let values = perLedger[book.text("id")] ?? Amounts()
            var fields = presentation(values.total, book)
            fields["ledger"] = .string(book.text("name"))
            fields["ledger_type"] = .string(book.tradeBook ? "trading" : "accounting")
            fields["count"] = .count(values.count)
            return fields
        }
        var total = totals.summary(hideMixed: true)
        total["maximum_cny"] = .number(rows.map(\.amountCNY).max() ?? 0)
        total["minimum_cny"] = .number(rows.map(\.amountCNY).min() ?? 0)
        let trades: Fields = [
            "count": .count(totals.tradingCount), "buy_amount_cny": .yuan(totals.buy),
            "sell_amount_cny": .yuan(totals.sell),
            "note": .string("买入与卖出金额不等同普通记账本的支出与收入，利润请调用 get_trading_summary"),
        ]
        return [
            "trace": trace("aggregate_transactions", "聚合统计（\(group)）", truncated: order.count > 100),
            "calculation_currency": .string("CNY"), "mixed_ledger_types": .bool(totals.mixed),
            "total": .object(total), "accounting_summary": .object(totals.accounting),
            "trading_summary": .object(trades), "groups": .records(grouped),
            "truncated": .bool(order.count > 100), "per_ledger": .records(byLedger),
        ]
    }

    func trading() throws -> Fields {
        var summaries: [Fields] = []
        for book in books where book.tradeBook {
            let id = book.text("id")
            let selected = rows.filter { $0.text("ledgerId") == id }
            // 7.7.1 filters counts, calculates realized results over the whole period
            // and shows current inventory across all dates, including older lots.
            let ledgerRows = data.rows.filter { !$0.deleted && $0.text("ledgerId") == id }
            let realized = try LedgerMath.inventory(
                ledgerRows, ledgerID: id, from: dates.lowerBound, through: dates.upperBound)
            var quantities: [String: Decimal] = [:]
            for row in ledgerRows {
                let quantity = row["tradeQuantity"]?.number ?? 0
                let action = row.text("tradeAction")
                quantities[row.text("categoryId"), default: 0] +=
                    action == "buy" ? quantity : action == "sell" ? -quantity : 0
            }
            var inventory: [Fields] = []
            for category in categories where !category.deleted && category.text("ledgerId") == id {
                let count = quantities[category.text("id")] ?? 0
                if count != 0 {
                    inventory.append(["category": .string(category.text("name")), "quantity": .number(count)])
                }
            }
            let amounts: Fields = [
                "revenue": .object(presentation(realized.profit + realized.cost, book)),
                "cost": .object(presentation(realized.cost, book)),
                "profit": .object(presentation(realized.profit, book)),
            ]
            summaries.append([
                "ledger": .string(book.text("name")),
                "buy_count": .count(selected.filter { $0.kind(in: book) == "buy" }.count),
                "sell_count": .count(selected.filter { $0.kind(in: book) == "sell" }.count),
                "realized": .object(amounts), "inventory": .records(inventory),
            ])
        }
        var result: Fields = ["trace": trace("get_trading_summary", "买卖本统计"), "summaries": .records(summaries)]
        if summaries.isEmpty { result["note"] = .string("当前范围没有买卖本") }
        return result
    }
}
