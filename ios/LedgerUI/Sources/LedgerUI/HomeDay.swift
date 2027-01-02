import LedgerCore
import SwiftUI

struct HomeDay: View {
    let model: LedgerHomeModel
    @Binding var selection: HomeSelection
    let book: HomeBook
    let section: HomeSection
    let highlight: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 8) {
            if let date = section.day { heading(date) }
            // A value-sorted period can put every transaction into a single section.
            LazyVStack(spacing: 0) {
                ForEach(section.rows, id: \.recordID) { item in
                    BillRow(
                        model: model, selection: $selection, book: book, row: item,
                        showDate: section.day == nil, highlighted: highlight == item.recordID
                    )
                    .padding(.bottom, item.recordID == section.rows.last?.recordID ? 0 : 1)
                    .overlay(alignment: .bottom) {
                        if item.recordID != section.rows.last?.recordID {
                            Color.disc.opacity(scheme == .dark ? 0.5 : 1).frame(height: 1)
                        }
                    }
                    .id(item.recordID)
                }
            }
            .padding(1).background(Color.card.opacity(0.8)).background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(scheme == .dark ? 0.05 : 0.4)))
            .smallShadow()
        }
    }

    private func heading(_ date: Date) -> some View {
        let calendar = Calendar(identifier: .gregorian)
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
        let month = String(format: "%02d月", calendar.component(.month, from: date))
        return HStack(alignment: .bottom, spacing: 12) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", calendar.component(.day, from: date)))
                    .font(.system(size: 14, weight: .bold))
                Text(calendar.isDateInToday(date) ? "今天" : "\(month) / 星期\(weekday)")
                    .foregroundStyle(Color.secondaryInk).font(.system(size: 12))
            }.frame(height: 20)
            Spacer(minLength: 0)
            if section.income > 0 {
                Text("+" + book.money(section.income, symbol: false)).foregroundStyle(Color.positive)
            }
            if section.expense > 0 {
                Text("-" + book.money(section.expense, symbol: false)).foregroundStyle(Color.ink.opacity(0.6))
            }
        }
        .font(.system(size: 12, weight: .medium)).padding(.horizontal, 12)
    }
}

private struct BillRow: View {
    let model: LedgerHomeModel
    @Binding var selection: HomeSelection
    let book: HomeBook
    let row: Fields
    let showDate: Bool
    let highlighted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var id: String { row.recordID }
    private var selected: Bool { selection.ids.contains(id) }
    private var accent: Color { Color(uiColor: model.tint) }
    private var category: Fields? { book.byID[row["categoryId"]?.string ?? ""] }
    private var name: String { category?["name"]?.string ?? "" }
    private var income: Bool { row["type"] == .string("income") }
    private var detail: TradeDetail? { book.details[id] }
    private var amount: Decimal { row["amount"]?.number ?? 0 }
    private var quantity: Decimal { row["tradeQuantity"]?.number ?? 0 }
    private var soldOut: Bool { book.trading && !income && quantity > 0 && (detail?.sold ?? 0) >= quantity }
    private var attachments: [String] { row["attachments"]?.array?.compactMap(\.string) ?? [] }

    private func count(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: LedgerMath.rounded(value)).stringValue
    }

    private var annotation: String {
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(ms: row["date"]?.millis ?? 0)
        let created = Date(ms: row["createdAt"]?.millis ?? date.ms)
        var parts: [String] = []
        if showDate {
            parts.append(
                String(
                    format: "%02d.%02d", calendar.component(.month, from: date),
                    calendar.component(.day, from: date)))
        }
        parts.append(
            String(
                format: "%02d:%02d", calendar.component(.hour, from: created),
                calendar.component(.minute, from: created)))
        if book.trading {
            parts.append(income ? "卖出" : "买入")
            if !income, let cost = detail?.unitCost {
                parts.append("单个成本 " + book.money(cost, symbol: false))
            }
            if !income, let sold = detail?.sold, sold > 0 { parts.append("已卖 \(count(sold)) 个") }
            if income, let fee = row["tradeFeeAmount"]?.number, fee != 0 {
                parts.append("手续费 " + book.money(fee, symbol: false))
            }
            if let code = row["currencyCode"]?.string, code != "CNY",
                let original = row["originalGrossAmount"]?.number, original != 0
            {
                parts.append("原币种 " + LedgerMoney.format(original, code: code))
            }
        }
        if let note = row["note"]?.string, !note.isEmpty { parts.append(note) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            if selection.active {
                Circle().fill(selected ? accent : Color.clear)
                    .overlay(Circle().strokeBorder(selected ? accent : Color.unchecked))
                    .frame(width: 20, height: 20)
                    .overlay {
                        if selected {
                            LedgerIcon("Check", 12).foregroundStyle(.white).transition(
                                .scale(scale: 0.55).combined(with: .opacity))
                        }
                    }
                    .animation(reduced ? nil : LedgerMotion.selection, value: selected)
                    .allowsHitTesting(false)
            }
            LedgerIcon(category?["icon"]?.string ?? "Circle", 16).foregroundStyle(accent)
                .frame(width: 36, height: 36).background(Color.disc, in: Circle()).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(name).font(.system(size: 14, weight: .medium)).allowsHitTesting(false)
                    if !attachments.isEmpty { images }
                }.frame(minHeight: 20)
                Text(annotation).font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 15)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            value.fixedSize().allowsHitTesting(false)
            if !selection.active {
                Button {
                    Task { _ = await model.update([row], changes: ["isDeleted": .bool(true)]) }
                } label: {
                    LedgerIcon("X", 16).foregroundStyle(Color(0xd1d5db)).padding(8).contentShape(Rectangle())
                }
                .accessibilityLabel("删除" + name).disabled(model.saving).padding(.trailing, -8)
            }
        }
        .padding(14)
        .background {
            Button {
                if selection.active {
                    selection.toggle(id)
                    model.play(.tick, haptic: .light)
                } else {
                    model.overlay = .edit(row)
                }
            } label: {
                Rectangle().fill(highlighted ? accent.opacity(0.10) : Color.clear).contentShape(Rectangle())
            }
            .buttonStyle(BillPressStyle(tint: accent))
            .accessibilityLabel(name + " " + book.money(amount) + " " + annotation)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .overlay {
            if highlighted { Rectangle().strokeBorder(accent.opacity(0.2), lineWidth: 2).allowsHitTesting(false) }
        }
        .opacity(soldOut ? 0.5 : 1)
    }

    private var images: some View {
        Button {
            model.play(.click)
            model.overlay = .images(attachments)
        } label: {
            HStack(spacing: 2) {
                LedgerIcon("Image", 16, stroke: 2.5)
                if attachments.count > 1 { Text("\(attachments.count)").font(.system(size: 10, weight: .bold)) }
            }
            .foregroundStyle(accent).opacity(0.7)
        }
        .accessibilityLabel("预览 \(attachments.count) 张图片")
    }

    @ViewBuilder private var value: some View {
        if book.trading {
            VStack(alignment: .trailing, spacing: 0) {
                Text(count(quantity) + " 个").font(.system(size: 16, weight: .bold)).frame(height: 24)
                    .foregroundStyle(income ? Color.positive : .negative)
                Text((income ? "卖出 " : "买入 ") + book.money(amount, symbol: false))
                    .foregroundStyle(Color.secondaryInk).frame(height: 15)
                if income || detail != nil {
                    let profit = detail?.profit
                    Text("利润 " + profitText(profit)).fontWeight(.semibold)
                        .foregroundStyle(Color.profit(profit ?? 0, zero: .secondaryInk)).frame(height: 15)
                }
            }
            .font(.system(size: 10)).monospacedDigit().frame(minWidth: 76, alignment: .trailing)
        } else {
            Text((income ? "+" : "-") + book.money(amount, symbol: false))
                .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                .foregroundStyle(income ? Color.positive : .ink)
        }
    }

    private func profitText(_ value: Decimal?) -> String {
        guard let value else { return "-" }
        let sign = value > 0 ? "+" : (value < 0 ? "-" : "")
        return sign + book.money(abs(value), symbol: false)
    }
}

private struct BillPressStyle: ButtonStyle {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(tint.opacity(configuration.isPressed ? 0.09 : 0))
            .animation(
                reduced ? nil : .smooth(duration: configuration.isPressed ? 0.065 : 0.18),
                value: configuration.isPressed)
    }
}
