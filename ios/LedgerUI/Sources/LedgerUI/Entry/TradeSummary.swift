import LedgerCore
import SwiftUI

struct TradeField: View {
    let draft: EntryDraft
    let field: EntryDraft.Field
    let accent: Color
    let activate: (EntryDraft.Field) -> Void

    var body: some View {
        let fee = field == .feeRate
        let active = field == draft.field
        let shape = RoundedRectangle(cornerRadius: fee ? 6 : 8)
        Button {
            activate(field)
        } label: {
            Text(fee ? draft.fee : draft.quantity)
                .lineLimit(1).minimumScaleFactor(0.65)
                .font(.system(size: fee ? 12 : 14)).monospacedDigit().foregroundStyle(Color.ink)
                .padding(.horizontal, fee ? 8 : 12)
                .frame(width: fee ? 64 : 96, height: fee ? 26 : 34, alignment: .leading)
                .background(Color.panel, in: shape)
                .overlay(shape.strokeBorder(active ? accent : Color.border))
                .background(shape.stroke(accent.opacity(active ? 0.15 : 0), lineWidth: 4))
        }
        .accessibilityLabel(fee ? "卖出手续费率" : (draft.buying ? "买入数量" : "卖出数量"))
        .accessibilityValue(fee ? draft.fee : draft.quantity)
    }
}

struct TradeSummary: View {
    let draft: EntryDraft
    let accent: Color
    let loading: Bool
    let activate: (EntryDraft.Field) -> Void

    private var subtotal: String {
        guard let amount = draft.subtotal, let price = try? draft.amount.result() else { return "-" }
        let code = draft.currency
        var text =
            "\(EntryDraft.formatted(price)) \(code) × \(EntryDraft.formatted(draft.units)) = \(EntryDraft.formatted(amount)) \(code)"
        if code != "CNY", let rate = draft.rate {
            text += " ≈ \(EntryDraft.formatted(amount * rate.cny)) CNY"
        }
        return text
    }

    private var snapshot: String {
        let code = draft.currency
        var text = "原币种 \(code)"
        guard let rate = draft.rate else { return text }
        text += " · 入账汇率 1 \(code) = \(EntryDraft.formatted(rate.cny)) CNY"
        if let stamp = draft.original?["exchangeRateUpdatedAt"]?.millis, stamp > 0 {
            text += " · " + EntryKeypad.dateLabel(Date(ms: stamp))
        }
        return text
    }

    var body: some View {
        let quote = draft.preview
        VStack(alignment: .leading, spacing: 8) {
            if draft.buying {
                HStack(spacing: 12) {
                    Text("数量")
                    TradeField(draft: draft, field: .quantity, accent: accent, activate: activate)
                    Spacer(minLength: 0)
                    Text("买入后增加库存")
                }
            }
            Text("小计 \(subtotal)")
            amountRow(quote)
            if !draft.buying { profitRow(quote) }
            if draft.original != nil && draft.currency != "CNY" {
                Text(snapshot).font(.system(size: 10))
            }
            if let url = EntryRate.attribution {
                Link("Rates By Exchange Rate API", destination: url)
                    .font(.system(size: 10)).foregroundStyle(Color.secondaryInk).underline()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(Color.pair(0xf9fafb, 0x18181b).opacity(0.6))
        .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
    }

    private func amountRow(_ quote: LedgerMath.Quote?) -> some View {
        let fee = EntryDraft.formatted(quote?.fee ?? 0)
        let fallback = draft.rate == nil ? (loading ? "汇率刷新中" : "需联网刷新汇率") : "-"
        let total = quote.map { EntryDraft.formatted($0.amount) + " CNY" } ?? fallback
        return HStack(spacing: 0) {
            if draft.buying {
                Text("手续费 \(EntryDraft.raw(draft.feePercent ?? 0))%：\(fee)")
            } else {
                HStack(spacing: 4) {
                    Text("手续费")
                    TradeField(draft: draft, field: .feeRate, accent: accent, activate: activate)
                    Text("%：\(fee)")
                }
            }
            Spacer(minLength: 12)
            Text("最终金额 \(total)").foregroundStyle(Color.ink).fontWeight(.semibold)
                .multilineTextAlignment(.trailing)
        }.minimumScaleFactor(0.8)
    }

    private func profitRow(_ quote: LedgerMath.Quote?) -> some View {
        let cost = draft.sellCost
        let profit = cost.flatMap { basis in quote.map { LedgerMath.rounded($0.amount - basis) } }
        return HStack {
            Text("成本 \(cost.map(EntryDraft.formatted) ?? "-")")
            Spacer()
            Text("预计利润 \(profit.map(EntryDraft.formatted) ?? "-")")
                .fontWeight(.semibold)
                .foregroundStyle(profit.map { Color.profit($0, zero: .ink) } ?? Color.secondaryInk)
        }
    }
}
