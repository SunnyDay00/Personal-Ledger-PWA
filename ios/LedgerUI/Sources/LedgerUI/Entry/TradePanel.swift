import LedgerCore
import SwiftUI
import UIKit

struct TradePanel: View {
    @Binding var draft: EntryDraft
    let model: LedgerHomeModel
    @Binding var notice: String?
    var allocationFocus: FocusState<String?>.Binding
    let activate: (EntryDraft.Field) -> Void

    private var accent: Color { Color(uiColor: model.tint) }
    private var title: String {
        let name = draft.selected?["name"]?.string ?? ""
        if draft.buying { return name + (draft.cardCategory ? " 卡密买入" : " 普通买入") }
        return name + (draft.cardCategory ? " 可卖卡密" : " 可卖批次")
    }
    private var detail: String {
        if draft.buying {
            let currency = draft.currency
            return
                "买入手续费 \(EntryDraft.raw(draft.defaultFee))% · \(currency) \(LedgerCurrencies.names[currency] ?? "")"
        }
        let total = draft.cardCategory ? Decimal(draft.selectedCards.count) : draft.allocated
        return "已选 \(EntryDraft.formatted(total)) / 可卖 \(EntryDraft.formatted(draft.inventory))"
    }

    var body: some View {
        LazyVStack(spacing: 12) {
            if draft.selected != nil {
                HStack {
                    caption(title, detail)
                    Spacer(minLength: 0)
                    Button("更换类目") { draft.choosing = true }.tradePill(accent)
                }
                if draft.buying {
                    if draft.cardCategory { keysToBuy }
                } else if draft.cardCategory {
                    keysToSell
                } else if draft.available.isEmpty {
                    empty("没有可卖的买入批次")
                } else {
                    ForEach(draft.available, id: \.id) { lot in allocation(lot) }
                }
            }
        }
        .foregroundStyle(Color.ink)
        .padding(16)
    }

    private func caption(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text(detail).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
        }
    }

    private func empty(_ title: String) -> some View {
        VStack(spacing: 8) {
            LedgerIcon("PackageOpen", 32)
            Text(title).font(.system(size: 14))
        }.padding(.vertical, 40).foregroundStyle(Color.secondaryInk)
    }

    private var keysToBuy: some View {
        LazyVStack(spacing: 8) {
            HStack(spacing: 8) {
                caption("本次买入卡密", "点击卡密槽显示粘贴操作")
                Spacer(minLength: 0)
                Text("\(draft.cardCount) 个").font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(Color.secondaryInk)
                if draft.cardCount > 0 {
                    Button("粘贴全部") { paste(0) }.tradePill(accent)
                }
            }.padding(.bottom, 4)
            if draft.cardCount == 0 {
                Text("先输入买入数量").font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                    .frame(maxWidth: .infinity).frame(height: 64)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12).strokeBorder(
                            Color.border, style: StrokeStyle(dash: [4, 4])))
            }
            ForEach(0..<draft.cardCount, id: \.self) { index in slot(index) }
        }
        .padding(16).tradePanel(radius: 16)
    }

    private func number(_ index: Int, size: CGFloat) -> some View {
        Text("\(index + 1)").font(.system(size: 12, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: size, height: size).foregroundStyle(accent).background(accent.opacity(0.1), in: Circle())
    }

    private func slot(_ index: Int) -> some View {
        let text = draft.keySlots[index]?.value ?? ""
        let active = draft.selectedSlot == index
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                number(index, size: 28)
                Button {
                    draft.selectedSlot = index
                } label: {
                    Text(text.isEmpty ? "点击粘贴卡密 \(index + 1)" : text)
                        .lineLimit(1).font(.system(size: 14))
                        .foregroundStyle(text.isEmpty ? Color.secondaryInk : .ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .background(active ? accent.opacity(0.05) : Color.pair(0xf9fafb, 0x27272a), in: shape)
                        .overlay(shape.strokeBorder(active ? accent : .border))
                }
            }
            if active {
                HStack(spacing: 8) {
                    Button("粘贴") { paste(index) }.tradePill(accent, filled: true)
                    if !text.isEmpty {
                        Button("清空") { draft.keySlots[index]?.value = "" }.tradePill(.secondaryInk)
                    }
                }.padding(.leading, 36)
            }
        }
    }

    private func paste(_ index: Int) {
        do {
            try draft.pasteCards(UIPasteboard.general.string ?? "", from: index)
            model.play(.success, haptic: .light)
        } catch { notice = error.localizedDescription }
    }

    @ViewBuilder private var keysToSell: some View {
        let cards = draft.selectedCards
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("卖出数量").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                TradeField(draft: draft, field: .quantity, accent: accent, activate: activate)
                Spacer(minLength: 0)
                Menu {
                    Button("自动选择") { draft.setBatch(false) }
                    Button("按批次选择") { draft.setBatch(true) }
                } label: {
                    HStack(spacing: 4) {
                        Text(draft.batchMode ? "按批次选择 \(cards.count)/\(draft.cardCount)" : "自动选择")
                        LedgerIcon("ChevronDown", 12)
                    }.font(.system(size: 12)).padding(8).background(
                        Color.panel, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if draft.batchMode && !draft.available.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(draft.available, id: \.id) { lot in allocation(lot) }
                    }
                }.frame(maxHeight: 160)
            }
            HStack {
                Text("已列出 \(cards.count) 个").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("复制全部") {
                    UIPasteboard.general.string = cards.map(\.card.value).joined(separator: "\n")
                    model.play(.success, haptic: .light)
                    notice = "已复制全部卡密"
                }.tradePill(accent).disabled(cards.isEmpty).opacity(cards.isEmpty ? 0.5 : 1)
            }
        }.padding(12).tradePanel()
        if draft.available.isEmpty {
            empty("没有可卖卡密")
        } else if cards.isEmpty {
            Text(draft.batchMode ? "展开后选择买入批次" : "输入卖出数量后自动列出卡密")
                .font(.system(size: 14)).foregroundStyle(Color.secondaryInk).padding(.vertical, 32)
        } else {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, item in
                soldCard(item, index: index)
            }
        }
    }

    private func soldCard(_ item: AllocatedCard, index: Int) -> some View {
        HStack(spacing: 8) {
            number(index, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.card.value).font(.system(size: 12, weight: .medium)).textSelection(.enabled)
                Text(source(item)).lineLimit(1).font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button {
                UIPasteboard.general.string = item.card.value
                model.play(.success, haptic: .light)
            } label: {
                HStack(spacing: 4) {
                    LedgerIcon("Copy", 12)
                    Text("复制")
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
                .padding(.horizontal, 10).frame(height: 28).background(Color.panel, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.border))
            }.accessibilityLabel("复制单个卡密")
        }.padding(10).tradePanel()
    }

    private func dateText(_ row: Fields) -> String {
        row["date"]?.millis.map { EntryKeypad.dateLabel(Date(ms: $0)) } ?? ""
    }

    private func source(_ item: AllocatedCard) -> String {
        guard let row = draft.entries[item.lot] else { return "来自买入记录" }
        let note = row["note"]?.string ?? ""
        let cost =
            draft.available.first { $0.id == item.lot }.map { " · 成本 " + EntryDraft.formatted($0.unitCost) } ?? ""
        return "来自 \(dateText(row)) \(note.isEmpty ? "买入记录" : note)\(cost)"
    }

    private func allocation(_ lot: LedgerMath.Lot) -> some View {
        let row = draft.entries[lot.id] ?? [:]
        let note = row["note"]?.string ?? ""
        let buy = EntryDraft.formatted(row["tradeQuantity"]?.number ?? 0)
        let cards = draft.cardCategory
        let extra = (row["attachments"]?.array ?? []).isEmpty ? "" : "  有图片"
        let rest =
            cards
            ? "可选 \(lot.keys.count)"
            : "剩余 \(EntryDraft.formatted(lot.remaining))  成本 \(EntryDraft.formatted(lot.unitCost))\(extra)"
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(note.isEmpty ? "买入记录" : note).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text("\(dateText(row))  买入 \(buy)  \(rest)").font(.system(size: 11)).foregroundStyle(
                    Color.secondaryInk
                )
                .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            LotInput(lot: lot, cards: cards, value: draft.allocations[lot.id] ?? 0, focus: allocationFocus) {
                draft.setAllocation(lot, $0)
            }
        }.padding(cards ? 8 : 12).tradePanel(active: draft.allocations[lot.id] != nil ? accent : nil)
    }
}

private struct LotInput: View {
    let lot: LedgerMath.Lot
    let cards: Bool
    let value: Decimal
    var focus: FocusState<String?>.Binding
    let update: (Decimal) -> Void
    @State private var buffer: String?
    private var size: CGFloat { cards ? 28 : 32 }

    var body: some View {
        HStack(spacing: 4) {
            step(-1)
            TextField(
                "0", text: Binding(get: { buffer ?? (value == 0 ? "" : EntryDraft.raw(value)) }, set: { edit($0) })
            )
            .keyboardType(cards ? .numberPad : .decimalPad)
            .focused(focus, equals: lot.id)
            .onChange(of: focus.wrappedValue) { _, next in if next != lot.id { buffer = nil } }
            .multilineTextAlignment(.center).font(.system(size: 14)).monospacedDigit()
            .frame(width: cards ? 56 : 64, height: size)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.border))
            .accessibilityLabel("批次数量")
            step(1)
        }
    }

    private func edit(_ raw: String) {
        if raw.isEmpty {
            buffer = ""
            update(0)
            return
        }
        let text = raw.replacingOccurrences(of: ",", with: ".")
        guard text.range(of: cards ? #"^\d+$"# : #"^\d*(?:\.\d{0,2})?$"#, options: .regularExpression) != nil,
            let number = InputAmount.decimal(text == "." ? "0" : text)
        else { return }
        let limit = cards ? Decimal(lot.keys.count) : lot.remaining
        buffer = number > limit ? EntryDraft.raw(limit) : text
        update(min(number, limit))
    }

    private func step(_ delta: Decimal) -> some View {
        Button {
            buffer = nil
            focus.wrappedValue = nil
            update(value + delta)
        } label: {
            LedgerIcon(delta > 0 ? "Plus" : "Minus", 14)
                .frame(width: size, height: size).background(Color.disc, in: Circle())
        }.accessibilityLabel(delta > 0 ? "增加" : "减少")
    }
}

extension View {
    fileprivate func tradePanel(radius: CGFloat = 12, active: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return background(active?.opacity(0.05) ?? Color.card.opacity(0.8), in: shape)
            .overlay(shape.strokeBorder(active?.opacity(0.4) ?? Color.border))
    }

    fileprivate func tradePill(_ accent: Color, filled: Bool = false) -> some View {
        font(.system(size: 12, weight: .medium))
            .foregroundStyle(filled ? Color.white : accent)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(accent.opacity(filled ? 1 : 0.1), in: Capsule())
    }
}
