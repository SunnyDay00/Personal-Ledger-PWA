import LedgerCore
import SwiftUI

struct LedgerCardView: View {
    let card: LedgerCardData
    let active: Bool
    let accent: Color
    let choose: () -> Void
    let remove: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var positive: Color { Color.pair(0x16a34a, 0x4ade80) }
    private var balanceTint: Color { card.totals.balance < 0 ? .pair(0xef4444, 0xf87171) : positive }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        Button(action: choose) {
            VStack(spacing: 0) {
                identity.padding(.bottom, 16)
                LedgerDivider().stroke(
                    Color.pair(0xe5e7eb, 0x3f3f46),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                ).frame(height: 1)
                HStack(spacing: 16) {
                    metric(
                        card.expenseLabel, amount: card.totals.expense, count: card.totals.expenseCount,
                        color: .ink)
                    metric(
                        card.incomeLabel, amount: card.totals.income, count: card.totals.incomeCount,
                        color: positive)
                }.padding(.top, 12)
                Color.clear.frame(height: active ? 12 : 36)
            }
            .padding(active ? 16 : 17)
            .background(active ? Color.panel : Color.card, in: shape)
            .overlay {
                if active {
                    shape.stroke(accent, lineWidth: 2).padding(-1)
                } else {
                    shape.strokeBorder(Color.ink.opacity(0.05))
                }
            }
            .overlay(alignment: .topTrailing) {
                if active {
                    LedgerIcon("CheckCircle2", 20).foregroundStyle(accent)
                        .background(accent.opacity(0.1), in: Circle()).padding(12)
                }
            }
            .shadow(
                color: active ? accent.opacity(0.10) : .black.opacity(0.05),
                radius: active ? 8 : 1, y: active ? 6 : 1
            )
            .contentShape(shape)
        }
        .buttonStyle(LedgerCardStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint("切换到该账本")
        // The destructive action is a sibling, outside the selection button's gesture.
        .overlay(alignment: .bottomTrailing) {
            if !active {
                Button(action: remove) {
                    Text("删除账本").font(.system(size: 12)).foregroundStyle(Color.negative)
                        .padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
                }
                .accessibilityLabel("删除账本 " + card.name)
                .padding([.trailing, .bottom], 17)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: active)
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(card.initial).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.white)
                .frame(width: 48, height: 48).background(Color(card.themeRGB), in: Circle()).smallShadow()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(card.name).font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(active ? accent : Color.ink)
                        .lineLimit(2).minimumScaleFactor(0.78)
                        .frame(minWidth: 18, minHeight: 28, alignment: .leading)
                    Text(verbatim: card.balanceLabel)
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(balanceTint)
                        .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
                    Text("\(card.kindLabel) · \(card.currency)")
                        .font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 8).frame(height: 19)
                        .background(Color.pair(0xf3f4f6, 0x3f3f46), in: Capsule())
                        .layoutPriority(1)
                }
                Text("创建于 " + card.creationDate()).font(.system(size: 12))
                    .foregroundStyle(Color.pair(0x9ca3af, 0x6b7280)).frame(height: 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, active ? 20 : 0)
        }
        .multilineTextAlignment(.leading)
    }

    private func metric(_ title: String, amount: Decimal, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12)).foregroundStyle(Color(0x6b7280)).frame(height: 16)
                Text("共 \(count) 笔").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.pair(0x4b5563, 0x9ca3af)).frame(height: 16)
            }.fixedSize()
            Spacer(minLength: 0)
            Text(verbatim: card.money(amount)).font(.system(size: 16, weight: .medium)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity)
    }
}

private struct LedgerDivider: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

private struct LedgerCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
    }
}
