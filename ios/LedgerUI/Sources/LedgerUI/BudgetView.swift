import LedgerCore
import SwiftUI

extension Period {
    static var displayOrder: [Self] { [.week, .month, .year] }
    var shortName: String { self == .week ? "周" : (self == .month ? "月" : "年") }
}

enum InputAmount {
    static func decimal(_ text: String) -> Decimal? {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
        guard
            normalized.range(
                of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#,
                options: .regularExpression) != nil
        else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func display(_ amount: Decimal, rate: Decimal) -> String {
        NSDecimalNumber(decimal: LedgerMath.rounded(amount * rate)).stringValue
    }
}

struct BudgetView: View {
    let model: LedgerHomeModel
    let money: LedgerMoney
    private struct Cell: Hashable {
        let period: Period
        let target: LedgerBudget.Target
    }
    @State private var active: Period = .month
    @State private var drafts: [Cell: String] = [:]
    @FocusState private var focus: Cell?
    private var budget: LedgerBudget { model.budget }
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button("取消", action: close).foregroundStyle(Color.secondaryInk)
                Spacer()
                Text("预算设置").font(.system(size: 18, weight: .semibold))
                Spacer()
                Button("完成", action: close).fontWeight(.bold).foregroundStyle(accent)
            }
            .font(.system(size: 16)).padding(.horizontal, 16).frame(height: 56)
            .background(Color.card.opacity(0.8)).background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
            ScrollView {
                VStack(spacing: 24) {
                    enableCard
                    if budget.enabled {
                        displayCard
                        targetsCard
                        thresholdCard
                    }
                }
                .padding(16)
                .background { Color.page.onTapGesture { finishEditing() } }
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.page.ignoresSafeArea())
        .onChange(of: focus) { previous, _ in if let previous { commit(previous) } }
        .onDisappear { finishEditing() }
    }

    private var enableCard: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text("开启预算功能").font(.system(size: 16, weight: .medium)).frame(minHeight: 24)
                Text("在首页显示预算进度").font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(minHeight: 16)
            }
            Spacer()
            Button {
                finishEditing()
                model.changeBudget(.enabled(!budget.enabled))
            } label: {
                Capsule().fill(budget.enabled ? accent : Color.unchecked)
                    .frame(width: 48, height: 28)
                    .overlay(alignment: .leading) {
                        Circle().fill(.white).frame(width: 20, height: 20).smallShadow()
                            .offset(x: budget.enabled ? 24 : 4)
                    }
                    .animation(.easeInOut(duration: 0.15), value: budget.enabled)
            }
            .accessibilityLabel("开启预算功能").accessibilityValue(budget.enabled ? "开" : "关")
        }
        .padding(16).budgetSurface()
    }

    private var displayCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("首页显示").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.secondaryInk).frame(height: 16)
            HStack(spacing: 0) {
                ForEach(Period.displayOrder, id: \.rawValue) { period in
                    let selected = budget.display == period
                    Button {
                        finishEditing()
                        model.changeBudget(.display(period))
                    } label: {
                        Text(period.shortName + "预算")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(selected ? Color.ink : .secondaryInk)
                            .frame(maxWidth: .infinity).frame(height: 36)
                            .background {
                                if selected { RoundedRectangle(cornerRadius: 8).fill(Color.active).smallShadow() }
                            }
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(4).background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(16).budgetSurface()
    }

    private var targetsCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Period.displayOrder, id: \.rawValue) { period in
                    Button {
                        finishEditing()
                        active = period
                    } label: {
                        Text(period.shortName).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(active == period ? accent : Color.secondaryInk)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(active == period ? Color.pair(0xf9fafb, 0x27272a) : .clear)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(active == period ? .isSelected : [])
                }
            }
            Color.disc.frame(height: 1)
            VStack(spacing: 16) {
                amountField(.expense, "支出预算")
                amountField(.income, "收入目标")
            }
            .padding(16)
        }
        .budgetSurface()
    }

    private func amountField(_ target: LedgerBudget.Target, _ name: String) -> some View {
        let cell = Cell(period: active, target: target)
        let label = "\(name) (每\(active.shortName) · \(money.code))"
        let value = Binding<String>(
            get: {
                drafts[cell] ?? InputAmount.display(budget.amount(cell.period, target), rate: money.rate)
            },
            set: { raw in
                drafts[cell] = raw
                if let number = InputAmount.decimal(raw) {
                    model.changeBudget(.amount(cell.period, target, number / money.rate))
                }
            })
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                .padding(.leading, 4).frame(minHeight: 16)
            HStack(spacing: 8) {
                Text(money.code).font(.system(size: 16)).foregroundStyle(Color.secondaryInk)
                TextField("", text: value).keyboardType(.decimalPad).textFieldStyle(.plain)
                    .font(.system(size: 18)).focused($focus, equals: cell)
                    .accessibilityLabel(label)
            }
            .monospacedDigit().padding(.horizontal, 12).frame(height: 44)
            .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var thresholdCard: some View {
        let threshold = NSDecimalNumber(decimal: budget.threshold).intValue
        let value = Binding<Double>(
            get: { Double(threshold) }, set: { model.changeBudget(.threshold(Int($0))) })
        return VStack(spacing: 8) {
            HStack {
                Text("预算剩余提醒").fontWeight(.medium)
                Spacer()
                Text("\(threshold)%").fontWeight(.bold).foregroundStyle(accent)
            }
            .font(.system(size: 14)).frame(minHeight: 20)
            Slider(value: value, in: 50...100, step: 5).tint(accent)
                .accessibilityLabel("预算剩余提醒").accessibilityValue("\(threshold)%")
            Text("当支出达到预算的 \(threshold)% 时，进度条将变为红色示警。")
                .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16).budgetSurface()
    }

    private func commit(_ cell: Cell) {
        guard let raw = drafts.removeValue(forKey: cell) else { return }
        let amount = InputAmount.decimal(raw) ?? 0
        model.changeBudget(.amount(cell.period, cell.target, amount / money.rate))
    }

    private func finishEditing() {
        if let focus { commit(focus) }
        focus = nil
    }

    // Both controls close. Valid changes were already written by the input handlers.
    private func close() {
        finishEditing()
        model.overlay = nil
    }
}

extension View {
    fileprivate func budgetSurface() -> some View {
        background(Color.card).clipShape(RoundedRectangle(cornerRadius: 16)).smallShadow()
    }
}
