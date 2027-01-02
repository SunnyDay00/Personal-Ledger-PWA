import LedgerCore
import SwiftUI

struct HomeView: View {
    let model: LedgerHomeModel
    @Binding var selection: HomeSelection
    let book: HomeBook
    let timeline: HomeProjection
    let safe: EdgeInsets
    @State private var menu = false
    @State private var highlight: String?
    @State private var savedHighlight: String?
    @Namespace private var filterSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorScheme) private var scheme
    @State private var pulsing = false
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        GeometryReader { viewport in
            ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            periodPicker.padding(.bottom, 16)
                            cards.modifier(PeriodSwipe(model: model)).padding(
                                .bottom, timeline.budget == nil ? 8 : 12)
                            if let budget = timeline.budget { budgetCard(budget).padding(.bottom, 12) }
                            filters.padding(.bottom, 4)
                            if timeline.sections.isEmpty {
                                VStack(spacing: 12) {
                                    LedgerIcon("BookOpen", 48)
                                    Text("暂无账单").font(.system(size: 14)).frame(height: 20)
                                }
                                .foregroundStyle(Color.secondaryInk).opacity(0.5).padding(.vertical, 80)
                            }
                            ForEach(timeline.sections) { section in
                                HomeDay(
                                    model: model, selection: $selection, book: book, section: section,
                                    highlight: savedHighlight ?? highlight
                                )
                                .padding(.bottom, 16)
                                .transition(.opacity)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, safe.top + 72)
                        .padding(.bottom, safe.bottom + 96)
                    }
                    .scrollIndicators(.hidden)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: model.query.type)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: model.query.amount)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: model.query.newest)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: timeline.interval)
                    .task(id: model.savedEntry?.token) {
                        // A successful edit should not scroll the user away from the current list.
                        guard let saved = model.savedEntry, saved.created.duration(to: .now) < .seconds(1) else {
                            return
                        }
                        savedHighlight = nil
                        do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { savedHighlight = saved.id }
                        do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.36)) { savedHighlight = nil }
                    }
                    .task(id: model.jumpToken) {
                        guard let target = model.consumeJump(),
                            let group = timeline.sections.first(where: {
                                $0.rows.contains { $0.recordID == target }
                            })
                        else { return }
                        // Materialize a distant lazy section before targeting its row.
                        proxy.scrollTo(group.id, anchor: .center)
                        await Task.yield()
                        withAnimation(reduceMotion ? nil : .easeInOut) { proxy.scrollTo(target, anchor: .center) }
                        highlight = target
                        do { try await Task.sleep(for: .milliseconds(2200)) } catch { return }
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { highlight = nil }
                    }
                }
                if menu {
                    Color.clear.contentShape(Rectangle()).onTapGesture { menu = false }
                }
                HomeHeader(
                    model: model, selection: $selection, book: book, menu: $menu, top: safe.top,
                    width: viewport.size.width)
            }
        }
    }

    private func change(_ block: (inout HomeQuery) -> Void) {
        model.play(.tick, haptic: .light)
        model.changeQuery(block)
    }

    private var periodPicker: some View {
        LedgerPeriodPicker(model: model, title: timeline.title, feedback: true)
    }

    private var cards: some View {
        LedgerSummaryCards(
            book: book, income: timeline.income, expense: timeline.expense,
            thirdLabel: book.trading ? "利润" : "结余", third: timeline.third,
            thirdColor: book.trading ? .profit(timeline.third, zero: accent) : accent)
    }

    private func budgetCard(_ budget: HomeBudget) -> some View {
        let over = budget.status == .over
        let dark = scheme == .dark
        let border = dark ? Color(0x7f1d1d).opacity(0.3) : Color(0xfecaca)
        let ring = dark ? Color(0x7f1d1d).opacity(0.2) : Color(0xfee2e2)
        let fill: Color = over ? .negative : (budget.status == .warning ? .warning : accent)
        return Button {
            model.overlay = .budget
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("预算 " + book.money(budget.limit))
                    Spacer()
                    Text((over ? "超支 " : "剩余 ") + book.money(abs(budget.left)))
                        .fontWeight(over ? .bold : .medium)
                        .foregroundStyle(over ? Color.negative : .secondaryInk)
                }
                .foregroundStyle(Color.secondaryInk).frame(minHeight: 15).padding(.bottom, 6)
                GeometryReader { geo in
                    Capsule().fill(Color.disc)
                    Capsule().fill(fill).frame(width: geo.size.width * CGFloat(budget.progress))
                        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: budget.progress)
                }.frame(height: 10)
                if over {
                    HStack(spacing: 4) {
                        LedgerIcon("AlertCircle", 12)
                        Text("预算超支，请注意控制开销")
                        Spacer()
                    }
                    .frame(minHeight: 15).foregroundStyle(Color.negative).padding(.top, 8)
                    .opacity(pulsing ? 0.5 : 1)
                    .onChange(of: reduceMotion, initial: true) { _, reduced in
                        if reduced {
                            pulsing = false
                        } else {
                            withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) {
                                pulsing = true
                            }
                        }
                    }
                    .onDisappear { pulsing = false }
                }
            }
            .font(.system(size: 10)).padding(16)
            .background(
                over ? Color.pair(0xfef2f2, 0x7f1d1d).opacity(dark ? 0.1 : 0.5) : Color.clear,
                in: RoundedRectangle(cornerRadius: 15)
            )
            .originalCard(border: over ? border : .border)
            .overlay { if over { RoundedRectangle(cornerRadius: 17).inset(by: -0.5).stroke(ring, lineWidth: 1) } }
        }
    }

    private var filters: some View {
        let query = model.query
        return HStack(spacing: 12) {
            HStack(spacing: 0) {
                typeButton(nil, "全部")
                typeButton(.income, book.incomeLabel)
                typeButton(.expense, book.expenseLabel)
            }
            .padding(2).background(Color.segment, in: RoundedRectangle(cornerRadius: 8))
            .animation(reduceMotion ? nil : LedgerMotion.selection, value: query.type)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                orderButton(query.amount.label, query.amount.icon, active: query.amount != .off) {
                    change { $0.amount = $0.amount.next }
                }
                .accessibilityLabel(
                    query.amount == .off
                        ? "金额排序：关闭，点击按金额从大到小"
                        : (query.amount == .largest ? "金额排序：从大到小，点击按金额从小到大" : "金额排序：从小到大，点击关闭金额排序"))
                orderButton(query.newest ? "正序" : "倒序", query.newest ? "ArrowDownCircle" : "ArrowUpCircle") {
                    change { $0.newest.toggle() }
                }
                .accessibilityLabel(query.newest ? "正序，最新日期在上，点击切换倒序" : "倒序，最早日期在上，点击切换正序")
            }
        }
    }

    private func typeButton(_ type: LedgerEntryType?, _ label: String) -> some View {
        ledgerSegment(label, selected: model.query.type == type, compact: true, namespace: filterSelection) {
            selection.ids.removeAll()
            change { $0.type = type }
        }
    }

    private func orderButton(
        _ title: String, _ icon: String, active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                LedgerIcon(icon, 14)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(height: 24).padding(.horizontal, 8)
            .foregroundStyle(active ? accent : Color.secondaryInk)
            .background(active ? accent.opacity(0.1) : Color.segment, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct LedgerPeriodPicker: View {
    let model: LedgerHomeModel
    let title: String
    let feedback: Bool
    @Namespace private var periodSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func change(_ block: (inout HomeQuery) -> Void) {
        if feedback { model.play(.tick) }
        model.changeQuery(block)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 0) {
                Button {
                    model.stepPeriod(-1)
                } label: {
                    LedgerIcon("ChevronLeft", 20).padding(4)
                }
                .buttonStyle(LedgerPressStyle(scale: 0.85)).accessibilityLabel("上一周期")
                Spacer()
                Text(title).font(.system(size: 14, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Color.ink)
                    .contentTransition(
                        reduceMotion ? .identity : .numericText(value: model.date.timeIntervalSinceReferenceDate)
                    )
                    .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: title)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: model.stepPeriod(1)
                        case .decrement: model.stepPeriod(-1)
                        @unknown default: break
                        }
                    }
                Spacer()
                Button {
                    model.stepPeriod(1)
                } label: {
                    LedgerIcon("ChevronRight", 20).padding(4)
                }
                .buttonStyle(LedgerPressStyle(scale: 0.85)).accessibilityLabel("下一周期")
            }
            .foregroundStyle(Color.secondaryInk).padding(.horizontal, 8)
            HStack(spacing: 0) {
                ForEach([Period.week, .month, .year], id: \.rawValue) { period in
                    let title = period == .week ? "周" : (period == .month ? "月" : "年")
                    ledgerSegment(
                        title, selected: model.period == period, compact: false, namespace: periodSelection
                    ) {
                        change { $0.period = period }
                    }
                }
            }
            .padding(2).background(Color.segment, in: RoundedRectangle(cornerRadius: 8))
            .animation(reduceMotion ? nil : LedgerMotion.selection, value: model.period)
        }
        .modifier(PeriodSwipe(model: model))
    }

}

@MainActor private func ledgerSegment(
    _ title: String, selected: Bool, compact: Bool, namespace: Namespace.ID, action: @escaping () -> Void
)
    -> some View
{
    Button(action: action) {
        Text(title)
            .font(.system(size: compact ? 10 : 12, weight: .medium))
            .foregroundStyle(selected ? Color.ink : .secondaryInk)
            .frame(minWidth: compact ? 36 : 0, maxWidth: compact ? 36 : .infinity)
            .frame(height: compact ? 19 : 24)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6).fill(Color.active).smallShadow().matchedGeometryEffect(
                        id: "selection", in: namespace)
                }
            }
            .contentShape(Rectangle())
    }
    .accessibilityAddTraits(selected ? .isSelected : [])

}

struct LedgerSummaryCards: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let book: HomeBook
    let income: Decimal
    let expense: Decimal
    let thirdLabel: String
    let third: Decimal
    let thirdColor: Color

    var body: some View {
        HStack(spacing: 12) {
            card(book.incomeLabel, income, .positive)
            card(book.expenseLabel, expense, .negative)
            card(thirdLabel, third, thirdColor)
        }
    }
    private func card(_ title: String, _ amount: Decimal, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(height: 16)
            Text(verbatim: book.money(amount)).font(.system(size: 14, weight: .bold)).monospacedDigit()
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65).frame(height: 20)
                .contentTransition(
                    reduceMotion ? .identity : .numericText(value: NSDecimalNumber(decimal: amount).doubleValue)
                )
                .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: amount)
        }
        .frame(maxWidth: .infinity).padding(12).originalCard()
    }

}
