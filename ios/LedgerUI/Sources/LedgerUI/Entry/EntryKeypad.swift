import LedgerCore
import SwiftUI

struct EntryKeypad: View {
    @Binding var draft: EntryDraft
    let model: LedgerHomeModel
    let safeBottom: CGFloat
    let saving: Bool
    let submit: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var choosingDate = false
    @GestureState private var pressedOperator: String?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let calendar = Calendar(identifier: .gregorian)
    private var accent: Color { Color(uiColor: model.tint) }
    static let longPressSeconds = 0.45

    var body: some View {
        VStack(spacing: 0) {
            dateControls
            Color.border.frame(height: 1)
            Grid(horizontalSpacing: 0.5, verticalSpacing: 0.5) {
                GridRow {
                    digit("1")
                    digit("2")
                    digit("3")
                    operation("-", "÷", "/")
                }
                GridRow {
                    digit("4")
                    digit("5")
                    digit("6")
                    operation("+", "×", "*")
                }
                GridRow {
                    digit("7")
                    digit("8")
                    digit("9")
                    backspace
                }
                GridRow {
                    digit(".")
                    digit("0")
                    save.gridCellColumns(2)
                }
            }
            .font(.system(size: 24, weight: .light))
            .buttonStyle(EntryKeyStyle())
            .padding(.bottom, safeBottom)
            .background(Color.pair(0xe5e7eb, 0x27272a))
        }
        .sheet(isPresented: $choosingDate) {
            EntryCalendar(date: $draft.date) {
                choosingDate = false
                model.play(.tick, haptic: .light)
            }
        }
    }

    private var dateControls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(-1...1, id: \.self) { offset in
                    let day = calendar.date(byAdding: .day, value: offset, to: .now) ?? .now
                    let active = calendar.isDate(draft.date, inSameDayAs: day)
                    Button {
                        if !active { model.play(.tick, haptic: .light) }
                        draft.date = calendar.date(byAdding: .day, value: offset, to: .now) ?? .now
                    } label: {
                        Text(offset == 0 ? "今天" : (offset == -1 ? "昨天" : "明天"))
                            .padding(.horizontal, 12).frame(height: 20)
                            .foregroundStyle(active ? Color.white : .secondaryInk)
                            .background(active ? accent : Color.pair(0xe5e7eb, 0x27272a), in: Capsule())
                    }
                    .buttonStyle(LedgerPressStyle())
                    .animation(reduced ? nil : LedgerMotion.selection, value: active)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
            Button {
                choosingDate = true
            } label: {
                Text(Self.dateLabel(draft.date)).fontWeight(.medium).monospacedDigit()
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Color.pair(0xe5e7eb, 0x27272a), in: Capsule())
            }
        }
        .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.85)
        .padding(.horizontal, 16).frame(height: 40)
        .background(Color.pair(0xf9fafb, 0x18181b).opacity(0.5))
    }

    static func dateLabel(_ date: Date) -> String {
        SearchDay(date).text.replacingOccurrences(of: "-", with: "/")
    }

    private func press(_ key: String) {
        if draft.field != .amount && ["+", "-", "*", "/"].contains(key) { return }
        if key == "." && draft.field == .quantity && draft.cardCategory { return }
        let before = (draft.amount.raw, draft.quantity, draft.fee)
        draft.press(key)
        guard before != (draft.amount.raw, draft.quantity, draft.fee) else { return }
        model.play(key == "backspace" ? .delete : .click, haptic: .light)
    }

    private func digit(_ key: String) -> some View {
        Button {
            press(key)
        } label: {
            Text(key).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.card).contentShape(Rectangle())
        }
    }

    private func operation(_ short: String, _ glyph: String, _ long: String) -> some View {
        let hold = LongPressGesture(minimumDuration: Self.longPressSeconds, maximumDistance: 18)
            .updating($pressedOperator) { _, current, _ in current = short }
        let down = pressedOperator == short
        return Text(short)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.card)
            .overlay(alignment: .topTrailing) {
                Text(glyph).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    .padding(.top, 8).padding(.trailing, 12)
            }
            .overlay(Color.ink.opacity(down ? 0.08 : 0))
            .scaleEffect(down && !reduced ? 0.95 : 1)
            .animation(reduced ? nil : (down ? LedgerMotion.press : LedgerMotion.release), value: down)
            .contentShape(Rectangle())
            .gesture(
                hold.exclusively(before: TapGesture()).onEnded { event in
                    switch event {
                    case .first: press(long)
                    case .second: press(short)
                    }
                }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(short == "-" ? "减" : "加")
            .accessibilityHint(short == "-" ? "长按输入除号" : "长按输入乘号")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { press(short) }
            .accessibilityAction(named: Text(glyph)) { press(long) }
    }

    private var backspace: some View {
        Button {
            press("backspace")
        } label: {
            LedgerIcon("Delete", 24).foregroundStyle(Color(0xdc2626))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(scheme == .dark ? Color(0x7f1d1d).opacity(0.3) : Color(0xfee2e2))
                .contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel("删除")
    }

    private var save: some View {
        Button(action: submit) {
            Group {
                if saving {
                    LedgerIcon("Loader", 20).ledgerActivityRotation()
                } else {
                    Text(draft.original == nil ? "完成" : "保存").font(.system(size: 18, weight: .medium))
                }
            }
            .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(accent).contentShape(Rectangle())
        }
        .disabled(saving).opacity(saving ? 0.5 : 1)
    }
}

private struct EntryKeyStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(Color.ink.opacity(configuration.isPressed ? 0.085 : 0))
            .scaleEffect(configuration.isPressed && !reduced ? 0.95 : 1)
            .animation(
                reduced ? nil : (configuration.isPressed ? LedgerMotion.press : LedgerMotion.release),
                value: configuration.isPressed
            )
            .contentShape(Rectangle())
    }
}

private struct EntryCalendar: View {
    @Binding var date: Date
    let accept: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Date = .now

    var body: some View {
        VStack {
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("完成") {
                    date = Calendar(identifier: .gregorian).startOfDay(for: selection)
                    accept()
                }.fontWeight(.bold)
            }
            DatePicker("", selection: $selection, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
                .environment(\.calendar, Calendar(identifier: .gregorian))
        }
        .onAppear { selection = date }
        .padding(16).environment(\.locale, Locale(identifier: "zh_CN"))
        .presentationDetents([.medium, .large])
    }
}
