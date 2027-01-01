import LedgerCore
import SwiftUI

struct AutoRecordsView: View {
    @Bindable var state: AutoRecordModel
    let accent: Color
    private let green = Color.pair(0x16a34a, 0x4ade80)
    private let redTint = Color.pair(0xfef2f2, 0x361719)

    var body: some View {
        let list = state.list
        VStack(spacing: 0) {
            totals(list).zIndex(1)
            VStack(spacing: 0) {
                if list.rows.isEmpty {
                    Text("暂无自动记录").font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(list.rows) { item in
                        if item.id != list.rows.first?.id { Color.disc.frame(height: 1) }
                        row(item)
                    }
                }
            }.originalCard().padding(.top, 12)
            Button {
                state.open()
            } label: {
                Text("新建自动记录").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44).background(
                        accent, in: RoundedRectangle(cornerRadius: 16))
            }.padding(.top, 16)
        }.disabled(state.disabled)
            .alert(item: $state.deleting) { rule in
                Alert(
                    title: Text("删除这个自动记录？"), primaryButton: .cancel(Text("取消")),
                    secondaryButton: .destructive(Text("确定")) { state.submit(.delete(rule)) })
            }
    }

    private func totals(_ list: AutoRecordList) -> some View {
        HStack(spacing: 0) {
            Button {
                state.bulkMenu.toggle()
            } label: {
                metric("全部", "\(list.rows.count) 个", .ink)
            }.disabled(list.rows.isEmpty).opacity(list.rows.isEmpty ? 0.6 : 1)
            Color.border.frame(width: 1)
            metric("开启", "\(list.enabled) 个", accent)
            Color.border.frame(width: 1)
            metric("支出", LedgerMoney.format(list.expense, code: "CNY"), .negative)
            Color.border.frame(width: 1)
            metric("收入", LedgerMoney.format(list.income, code: "CNY"), green)
        }.frame(height: 52).originalCard()
            .overlay(alignment: .topLeading) {
                if state.bulkMenu && !list.rows.isEmpty {
                    let rules = list.rows.map(\.rule)
                    VStack(spacing: 0) {
                        bulk("全部开启", "CheckCircle2", accent, true, rules)
                        Color.border.frame(height: 1)
                        bulk("全部关闭", "XCircle", .secondaryInk, false, rules)
                    }.frame(width: 144).background(Color.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.border))
                        .shadow(color: .black.opacity(0.16), radius: 12, y: 8)
                        .offset(y: 58)
                }
            }
    }

    private func bulk(_ label: String, _ icon: String, _ color: Color, _ on: Bool, _ rules: [AutoRecordRule])
        -> some View
    {
        Button {
            state.submit(.all(on, expected: rules))
        } label: {
            HStack {
                Text(label).font(.system(size: 14))
                Spacer()
                LedgerIcon(icon, 16).foregroundStyle(color)
            }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle())
        }
    }

    private func metric(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 10)).foregroundStyle(Color.secondaryInk).frame(height: 16)
            Text(value).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                .lineLimit(1).foregroundStyle(color).frame(height: 20)
        }.padding(.horizontal, 8).frame(minWidth: 0, maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
    }

    private func row(_ item: AutoRecordList.Row) -> some View {
        let rule = item.rule
        let income = rule.type == "income"
        return HStack(spacing: 12) {
            Button {
                state.open(rule)
            } label: {
                LedgerIcon(rule.icon, 20).foregroundStyle(accent).frame(width: 44, height: 44)
                    .background(accent.opacity(0.1), in: Circle())
            }.accessibilityLabel("编辑\(rule.name)")
            Button {
                state.open(rule)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(rule.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                        if item.invalid {
                            Text("失效").font(.system(size: 10)).foregroundStyle(Color.negative)
                                .padding(.horizontal, 8).padding(.vertical, 2).background(redTint, in: Capsule())
                                .fixedSize()
                        }
                    }.frame(minHeight: 20)
                    Text(item.subtitle).frame(minHeight: 16)
                    Text(rule.schedule.label).frame(minHeight: 16)
                }.font(.system(size: 12)).foregroundStyle(Color.secondaryInk).lineLimit(1)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            VStack(alignment: .trailing, spacing: 8) {
                Text((income ? "+" : "-") + LedgerMoney.format(rule.amount, code: "CNY"))
                    .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(income ? green : .negative).lineLimit(1).minimumScaleFactor(0.7)
                Button {
                    state.submit(.toggle(rule))
                } label: {
                    Text(rule.enabled ? "已开启" : "已关闭").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(rule.enabled ? Color.white : .secondaryInk)
                        .padding(.horizontal, 8).frame(minWidth: 48, minHeight: 28)
                        .background(rule.enabled ? accent : Color.disc, in: Capsule())
                }.accessibilityLabel(rule.enabled ? "点击关闭自动记录" : "点击开启自动记录")
            }.layoutPriority(1)
            Button {
                state.deleting = rule
            } label: {
                LedgerIcon("Trash2", 16).foregroundStyle(Color.negative).frame(width: 32, height: 32)
                    .background(redTint, in: Circle())
            }.accessibilityLabel("删除自动记录")
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
}
