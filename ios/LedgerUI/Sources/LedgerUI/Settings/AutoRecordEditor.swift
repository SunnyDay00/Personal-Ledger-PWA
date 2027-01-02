import Foundation
import LedgerCore
import SwiftUI

struct AutoRecordEditor: View {
    @Bindable var state: AutoRecordModel
    let model: LedgerHomeModel
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        // Keep this presentation anchor mounted for the lifetime of the settings page.
        Color.clear.frame(width: 0, height: 0)
            .fullScreenCover(
                isPresented: Binding(
                    get: { state.presenting },
                    set: { if !$0 && state.presenting { state.dismiss() } }
                )
            ) {
                GeometryReader { geometry in
                    AutoRecordForm(state: state, accent: accent, safe: geometry.safeAreaInsets)
                        .ignoresSafeArea(.container, edges: .vertical)
                }
                .presentationBackground(.clear)
                .interactiveDismissDisabled()
                .buttonStyle(.plain)
                .foregroundStyle(Color.ink)
                .tint(accent)
                .alert(
                    model.errorMessage ?? "",
                    isPresented: Binding(
                        get: { state.presenting && model.errorMessage != nil },
                        set: { if !$0 { model.errorMessage = nil } }
                    )
                ) { Button("确定") { model.errorMessage = nil } }
            }
            .transaction { transaction in
                if reduced || model.settings["enableAnimations"]?.flag != true {
                    transaction.disablesAnimations = true
                }
            }
    }
}

private struct AutoRecordForm: View {
    @Bindable var state: AutoRecordModel
    let accent: Color
    let safe: EdgeInsets
    private var basic: Bool { state.step == .basic }
    private var creating: Bool { state.draft.original == nil }
    private let fill = Color.pair(0xf9fafb, 0x27272a)
    private let panel = Color.pair(0xf2f2f7, 0x09090b)
    private let rounded = RoundedRectangle(cornerRadius: 12)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        return ZStack {
            Color.black.opacity(0.3).background(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(spacing: 16) {
                        HStack(spacing: 8) {
                            segment("基本信息", selected: basic, small: true) { state.back() }
                            segment("记录规则", selected: !basic, small: true) { state.next() }
                        }.padding(4).background(Color.disc, in: rounded)
                        if basic { information } else { rule }
                    }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, safe.bottom + 32)
                }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively).id(state.step)
            }.background(panel).clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.1 : 0.7)))
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                .padding(12).padding(.top, safe.top).padding(.bottom, safe.bottom)
        }.accessibilityAddTraits(.isModal).disabled(state.disabled)
    }
    @Environment(\.colorScheme) private var scheme

    private var header: some View {
        HStack(spacing: 0) {
            Button(basic ? "取消" : "上一步") { if basic { state.dismiss() } else { state.back() } }
                .foregroundStyle(Color.secondaryInk).font(.system(size: 14, weight: .medium))
                .frame(width: 64, alignment: .leading)
            Spacer(minLength: 0)
            Text(creating ? "新建自动记录" : "编辑自动记录").font(.system(size: 16, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Button(basic ? "下一步" : "保存") {
                if basic { state.next() } else { state.submit(.save(state.draft)) }
            }.foregroundStyle(accent).font(.system(size: 14, weight: .semibold))
                .frame(width: 64, alignment: .trailing)
        }.padding(.horizontal, 16).frame(height: 56)
            .background(panel.opacity(0.95)).background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
    }

    private func segment(_ title: String, selected: Bool, small: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Text(title).font(.system(size: small ? 12 : 14, weight: .medium))
                .foregroundStyle(selected ? Color.ink : .secondaryInk)
                .frame(maxWidth: .infinity, minHeight: small ? 28 : 36)
                .background(selected ? Color.active : .clear, in: RoundedRectangle(cornerRadius: 8))
                .shadow(color: selected ? .black.opacity(0.05) : .clear, radius: 1, y: 1)
                .contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func field<Content: View>(_ label: String, gap: CGFloat = 4, @ViewBuilder content: () -> Content)
        -> some View
    {
        VStack(alignment: .leading, spacing: gap) {
            Text(label).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var information: some View {
        HStack(spacing: 12) {
            LedgerIcon(state.draft.icon, 24).foregroundStyle(accent).frame(width: 44, height: 44)
                .background(Color.active, in: Circle()).smallShadow()
            TextField("记录名称", text: $state.draft.name).font(.system(size: 16)).submitLabel(.done)
        }.padding(12).background(fill, in: RoundedRectangle(cornerRadius: 16))

        choices(
            "账本", items: state.books, selected: state.draft.ledgerID, empty: "暂无普通记账本",
            missing: "请选择普通记账本", select: state.selectLedger)
        field("图标", gap: 8) {
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 6), spacing: 8
                ) {
                    ForEach(CategoryIconTab.tabs.first?.icons ?? [], id: \.name) { icon in
                        let selected = state.draft.icon == icon.name
                        Button {
                            state.draft.icon = icon.name
                        } label: {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                                .background(selected ? accent : Color.active, in: rounded)
                                .overlay(
                                    LedgerIcon(icon.name, 20).foregroundStyle(
                                        selected ? Color.white : .secondaryInk)
                                )
                                .contentShape(Rectangle())
                        }.accessibilityLabel(icon.label).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(12)
            }.scrollIndicators(.hidden).frame(height: 256).background(fill, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func choiceLabel(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 14)).lineLimit(1)
            Spacer()
            LedgerIcon("ChevronDown", 14).foregroundStyle(Color.secondaryInk)
        }.padding(.horizontal, 12).frame(minHeight: 38).background(fill, in: rounded)
            .overlay(rounded.strokeBorder(Color.border)).contentShape(Rectangle())
    }

    private func choices(
        _ label: String, items: [Fields], selected: String, empty: String, missing: String,
        select: @escaping (String) -> Void
    ) -> some View {
        let title = items.first { $0.recordID == selected }?["name"]?.string ?? (items.isEmpty ? empty : missing)
        return field(label) {
            Menu {
                ForEach(items, id: \.recordID) { item in
                    Button {
                        select(item.recordID)
                    } label: {
                        Text(item["name"]?.string ?? "")
                        if item.recordID == selected { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                choiceLabel(title)
            }
            .accessibilityLabel(label).accessibilityValue(title).disabled(items.isEmpty)
        }
    }

    @ViewBuilder private var rule: some View {
        field("类型") {
            HStack(spacing: 0) {
                segment("支出", selected: state.draft.type == "expense") { state.selectType("expense") }
                segment("收入", selected: state.draft.type == "income") { state.selectType("income") }
            }.padding(4).background(Color.disc, in: rounded)
        }
        choices(
            "分类", items: state.categories, selected: state.draft.categoryID, empty: "暂无可用分类",
            missing: "请选择分类"
        ) { state.draft.categoryID = $0 }
        field("金额") {
            TextField("", text: $state.draft.amount).font(.system(size: 14)).keyboardType(.decimalPad)
                .accessibilityLabel("金额").padding(.horizontal, 12).frame(height: 38)
                .background(fill, in: rounded).overlay(rounded.strokeBorder(Color.border))
        }
        field("重复") {
            HStack(spacing: 0) {
                segment("每日", selected: state.draft.schedule.kind == .daily) { state.draft.schedule.kind = .daily }
                segment("每周", selected: state.draft.schedule.kind == .weekly) {
                    state.draft.schedule.kind = .weekly
                }
                segment("每月", selected: state.draft.schedule.kind == .monthly) {
                    state.draft.schedule.kind = .monthly
                }
            }.padding(4).background(Color.disc, in: rounded)
        }
        if state.draft.schedule.kind == .weekly { weekdays }
        if state.draft.schedule.kind == .monthly {
            field("日期") {
                Menu {
                    Picker("日期", selection: $state.draft.schedule.dayOfMonth) {
                        ForEach(1...31, id: \.self) { day in Text("\(day) 日").tag(day) }
                    }.pickerStyle(.inline)
                } label: {
                    choiceLabel("\(state.draft.schedule.dayOfMonth) 日")
                }
            }
        }
        field("时间") {
            DatePicker("时间", selection: clock, displayedComponents: .hourAndMinute)
                .datePickerStyle(.compact).labelsHidden()
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .environment(\.timeZone, .gmt).environment(\.calendar, clockCalendar)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .background(fill, in: rounded).overlay(rounded.strokeBorder(Color.border))
        }
        if creating {
            HStack {
                Text("创建后默认开启").font(.system(size: 14, weight: .medium))
                Spacer()
                Text("开启").font(.system(size: 12, weight: .semibold)).foregroundStyle(accent)
            }.padding(.horizontal, 12).frame(minHeight: 36).background(accent.opacity(0.1), in: rounded)
        } else {
            Toggle("启用", isOn: $state.draft.enabled).font(.system(size: 14, weight: .medium)).tint(accent)
                .padding(.horizontal, 12).padding(.vertical, 8).background(fill, in: rounded)
        }
    }

    private var weekdays: some View {
        field("星期", gap: 8) {
            HStack(spacing: 8) {
                ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                    let selected = state.draft.schedule.weekdays.contains(day)
                    Button {
                        if selected {
                            _ = state.draft.schedule.weekdays.remove(day)
                        } else {
                            _ = state.draft.schedule.weekdays.insert(day)
                        }
                    } label: {
                        Text(AutoRecordSchedule.days[day]).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Color.white : .secondaryInk)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(selected ? accent : Color.disc, in: Capsule())
                    }.accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    // A fixed day in UTC carries just HH:mm through DatePicker. Occurrences use the device's local calendar.
    private var clockCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
    private var clock: Binding<Date> {
        Binding(
            get: {
                let parts = state.draft.schedule.time.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2 else { return .now }
                return clockCalendar.date(
                    from: DateComponents(year: 2001, month: 1, day: 1, hour: parts[0], minute: parts[1])) ?? .now
            },
            set: { value in
                state.draft.schedule.time = String(
                    format: "%02d:%02d", clockCalendar.component(.hour, from: value),
                    clockCalendar.component(.minute, from: value))
            })
    }
}
