import LedgerCore
import SwiftUI

struct TradeCategoryPicker: View {
    let draft: EntryDraft
    let accent: Color
    let choose: (Fields) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消", action: close).frame(width: 40, height: 40, alignment: .leading)
                    .font(.system(size: 16)).foregroundStyle(Color.secondaryInk)
                Spacer(minLength: 0)
                VStack(spacing: 2) {
                    Text(draft.buying ? "选择买入类目" : "选择卖出类目")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink)
                    Text(draft.buying ? "选择后再录入单价和数量" : "选择后只显示该类目有剩余的买入批次")
                        .lineLimit(1).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                }
                Spacer(minLength: 0)
                Color.clear.frame(width: 40, height: 1)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                    ForEach(draft.categories, id: \.recordID) { category in cell(category) }
                }.padding(16)
            }.scrollIndicators(.hidden)
        }
        .background(Color.pair(0xf2f2f7, 0x09090b).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }

    private func cell(_ category: Fields) -> some View {
        let remaining = draft.stock(category)
        let disabled = !draft.buying && remaining <= 0
        let selected = !disabled && draft.categoryID == category.recordID
        let fee = EntryDraft.raw(category[draft.buying ? "buyFeeRate" : "sellFeeRate"]?.number ?? 0)
        let raw = category[draft.buying ? "buyCurrency" : "sellCurrency"]?.string?.uppercased() ?? "CNY"
        let code = LedgerCurrencies.names[raw] == nil ? "CNY" : raw
        let mode = category["tradeItemType"] == .string("cardKey") ? "卡密" : "普通"
        let action = draft.buying ? "买入" : "卖出"
        let disc = disabled ? Color.pair(0xe5e7eb, 0x27272a) : accent.opacity(0.10)
        let bg = disabled ? Color.pair(0xf3f4f6, 0x18181b) : (selected ? accent.opacity(0.05) : .card)
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button {
            choose(category)
        } label: {
            HStack(spacing: 12) {
                LedgerIcon(category["icon"]?.string ?? "HelpCircle", 16)
                    .frame(width: 36, height: 36).background(disc, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(category["name"]?.string ?? "").font(.system(size: 14, weight: .medium))
                        .lineLimit(1).foregroundStyle(disabled ? Color.secondaryInk : .ink)
                    Text("\(mode) · \(action)手续费 \(fee)% · \(code)")
                        .font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
                    if !draft.buying {
                        Text("可卖 \(EntryDraft.formatted(remaining))")
                            .font(.system(size: 10, weight: .medium)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2).background(disc, in: Capsule())
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(disabled ? Color.secondaryInk : accent)
            .multilineTextAlignment(.leading)
            .padding(12).background(bg, in: shape).overlay(shape.strokeBorder(selected ? accent : Color.border))
        }.buttonStyle(LedgerPressStyle(scale: 0.97)).disabled(disabled).opacity(disabled ? 0.6 : 1)
    }
}
