import LedgerCore
import SwiftUI

struct StatsBreakdownView: View {
    let model: LedgerHomeModel
    let book: HomeBook
    let periodTitle: String
    let target: StatsTarget
    let detail: StatsDetail
    let safe: EdgeInsets
    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var expense: Bool { target.type == .expense }
    private var label: String { expense ? book.expenseLabel : book.incomeLabel }
    private var accent: Color { StatsPalette.color(target.colorIndex) }
    private var grouping: String { target.grouping.rawValue }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 0) {
                    summary.padding(.bottom, 20)
                    if detail.sections.isEmpty {
                        VStack(spacing: 12) {
                            LedgerIcon("BookOpen", 48)
                            Text("该\(grouping)下暂无记录").font(.system(size: 14))
                        }
                        .foregroundStyle(Color.secondaryInk).opacity(0.6).padding(.vertical, 80)
                    }
                    ForEach(detail.sections) { section in
                        dailySection(section).padding(.bottom, 16)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, safe.bottom + 24)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.pair(0xffffff, 0x09090b).opacity(dark ? 0.56 : 0.52))
        .background(.ultraThinMaterial)
        .accessibilityAction(.escape) { model.stats.detail = nil }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button {
                model.stats.detail = nil
            } label: {
                LedgerIcon("ChevronLeft", 20).padding(8).contentShape(Rectangle())
            }.padding(.leading, -8).accessibilityLabel("返回统计")
            Spacer()
            Text(grouping + "明细").font(.system(size: 16, weight: .semibold))
            Spacer()
            Color.clear.frame(width: 36, height: 1)
        }
        .padding(.horizontal, 16).frame(height: 56).padding(.top, safe.top)
        .background(Color.pair(0xffffff, 0x09090b).opacity(dark ? 0.30 : 0.28))
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Color.white.opacity(dark ? 0.12 : 0.45).frame(height: 1) }
        .shadow(color: shadowColor, radius: 15, y: 12)
        .zIndex(1)
    }

    private var shadowColor: Color { dark ? .black.opacity(0.28) : Color(0x0f172a).opacity(0.08) }

    private var summary: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        return VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(grouping).font(.system(size: 12, weight: .semibold)).tracking(0.3)
                        .foregroundStyle(Color.secondaryInk).frame(height: 16)
                    Text(target.name).font(.system(size: 24, weight: .semibold))
                        .lineLimit(1).frame(height: 32).padding(.top, 8)
                    Text("\(book.name) · \(periodTitle) · \(label)").font(.system(size: 12))
                        .foregroundStyle(Color.secondaryInk).frame(minHeight: 16).padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Circle().fill(accent).frame(width: 12, height: 12)
                    .frame(width: 48, height: 48).background(
                        accent.opacity(31.0 / 255), in: RoundedRectangle(cornerRadius: 16))
            }
            HStack(spacing: 12) {
                summaryCard("总" + label, book.money(detail.total), expense ? .negative : .positive)
                summaryCard("记录数", "\(detail.count) 笔", .ink)
            }
        }
        .padding(21).background(Color.card.opacity(dark ? 0.56 : 0.54), in: shape)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.12 : 0.50)))
        .shadow(color: dark ? .black.opacity(0.30) : Color(0x0f172a).opacity(0.10), radius: 18, y: 16)
    }

    private func summaryCard(_ title: String, _ value: String, _ color: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(height: 16)
            Text(verbatim: value).font(.system(size: 18, weight: .bold))
                .foregroundStyle(color).monospacedDigit().frame(height: 28).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(17).background(Color.panel.opacity(dark ? 0.40 : 0.38), in: shape)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.10 : 0.45)))
    }

    private func dailySection(_ section: HomeSection) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        return VStack(spacing: 8) {
            if let day = section.day { dayTitle(day, section: section) }
            VStack(spacing: 0) {
                ForEach(section.rows, id: \.recordID) { row in
                    StatsTransactionRow(model: model, book: book, row: row)
                    if row.recordID != section.rows.last?.recordID {
                        Color.disc.opacity(dark ? 0.6 : 1).frame(height: 1)
                    }
                }
            }
            .padding(1).background(Color.card.opacity(dark ? 0.50 : 0.46))
            .background(.ultraThinMaterial).clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.12 : 0.45)))
            .shadow(color: shadowColor, radius: 16, y: 14)
        }
    }

    private func dayTitle(_ date: Date, section: HomeSection) -> some View {
        let cal = Calendar(identifier: .gregorian)
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][cal.component(.weekday, from: date) - 1]
        let text = String(format: "%02d月%02d日", cal.component(.month, from: date), cal.component(.day, from: date))
        return HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Text(cal.isDateInToday(date) ? "今天" : text).font(.system(size: 14, weight: .semibold)).frame(
                    height: 20)
                Text("星期" + weekday).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(height: 16)
            }
            Spacer()
            Text(verbatim: (expense ? "-" : "+") + book.money(section.income + section.expense))
                .monospacedDigit().font(.system(size: 12, weight: .semibold))
                .foregroundStyle(expense ? Color.ink.opacity(0.7) : Color.positive)
        }.padding(.horizontal, 4)
    }
}

struct StatsRowText {
    let title: String
    let meta: String
    let icon: String
    let amount: String
    let images: [String]

    init(row: Fields, book: HomeBook, zone: TimeZone = .current) {
        let category = book.byID[row["categoryId"]?.string ?? ""]
        let categoryName = category?["name"]?.string ?? ""
        let note = row["note"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let expense = row["type"] == .string("expense")
        title = note.isEmpty ? (categoryName.isEmpty ? "未知分类" : categoryName) : note
        icon = category?["icon"]?.string ?? "Circle"
        amount = (expense ? "-" : "+") + book.money(row["amount"]?.number ?? 0)
        images = row["attachments"]?.array?.compactMap(\.string) ?? []
        var parts: [String] = []
        if !categoryName.isEmpty && categoryName != title { parts.append(categoryName) }
        if book.trading {
            let qty = NSDecimalNumber(decimal: row["tradeQuantity"]?.number ?? 0).stringValue
            parts.append((expense ? book.expenseLabel : book.incomeLabel) + " \(qty) 个")
            if let fee = row["tradeFeeAmount"]?.number, fee != 0 { parts.append("手续费 " + book.money(fee)) }
        }
        let created = row["createdAt"]?.millis ?? 0
        let time = Date(ms: created != 0 ? created : (row["date"]?.millis ?? 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        parts.append(
            String(
                format: "%02d:%02d", calendar.component(.hour, from: time), calendar.component(.minute, from: time)
            ))
        meta = parts.joined(separator: " · ")
    }
}

/// Place the real image button outside the row recognizer, directly over its
/// reserved space. Image taps and holds cannot bubble into edit or jump.
private struct ImagePosition: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct StatsTransactionRow: View {
    let model: LedgerHomeModel
    let book: HomeBook
    let row: Fields
    @GestureState private var pressing = false

    var body: some View {
        let text = StatsRowText(row: row, book: book)
        let accent = Color(uiColor: model.tint)
        let hold = LongPressGesture(minimumDuration: 0.45, maximumDistance: 10)
        HStack(spacing: 12) {
            LedgerIcon(text.icon, 16).foregroundStyle(accent)
                .frame(width: 40, height: 40).background(Color.disc, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(text.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if !text.images.isEmpty {
                        imageIcon(text.images.count).hidden().anchorPreference(
                            key: ImagePosition.self, value: .bounds
                        ) { $0 }
                    }
                }.frame(height: 20)
                Text(text.meta).font(.system(size: 11)).foregroundStyle(Color.secondaryInk).lineLimit(1).frame(
                    height: 16)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Text(verbatim: text.amount).monospacedDigit().font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(row["type"] == .string("expense") ? Color.ink : .positive)
                LedgerIcon("ChevronRight", 16).foregroundStyle(Color.secondaryInk)
            }.layoutPriority(1)
        }
        .padding(14)
        .background(pressing ? Color.pair(0xf9fafb, 0x27272a) : Color.clear)
        .contentShape(Rectangle())
        .gesture(
            hold.exclusively(before: TapGesture())
                .updating($pressing) { _, held, _ in held = true }
                .onEnded { event in
                    switch event {
                    case .first: model.openTransactionOnHome(row)
                    case .second: edit()
                    }
                }
        )
        .focusable()
        .onKeyPress(.return) {
            edit()
            return .handled
        }
        .onKeyPress(.space) {
            edit()
            return .handled
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityHint("轻点编辑，长按在首页查看")
        .accessibilityAction { edit() }
        .accessibilityAction(named: Text("在首页查看")) { model.openTransactionOnHome(row) }
        .overlayPreferenceValue(ImagePosition.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let frame = geometry[anchor]
                    Button {
                        model.overlay = .images(text.images)
                    } label: {
                        imageIcon(text.images.count).foregroundStyle(accent).opacity(0.8)
                            .padding(5).contentShape(Rectangle())
                    }
                    .accessibilityLabel("查看图片，共\(text.images.count)张")
                    .position(x: frame.midX, y: frame.midY)
                }
            }
        }
    }

    private func edit() { model.overlay = .edit(row) }

    private func imageIcon(_ count: Int) -> some View {
        HStack(spacing: 2) {
            LedgerIcon("Image", 16, stroke: 2.5)
            if count > 1 { Text("\(count)").font(.system(size: 10, weight: .bold)) }
        }.fixedSize().layoutPriority(1)
    }
}
