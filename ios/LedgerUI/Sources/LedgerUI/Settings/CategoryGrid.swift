import LedgerCore
import SwiftUI

/// A single coordinate space keeps the lifted card under the finger while the
/// container scrolls. Slot zero is reserved for the green Add button.
struct CategoryGrid: View {
    let state: CategorySettingsModel
    let items: [Fields]
    let trading: Bool
    let accent: Color
    @Binding var scroll: ScrollPosition
    let offset: CGFloat
    let viewport: CGFloat
    let header: CGFloat
    @State private var frame = CGRect.zero
    @State private var source: String?
    @State private var over: String?
    @State private var startOffset: CGFloat = 0
    @State private var finger = CGPoint.zero
    @State private var translation = CGSize.zero
    @GestureState private var touching = false
    private var height: CGFloat { trading ? (state.sorting ? 162 : 132) : 112 }
    private let gap: CGFloat = 12
    private let shape = RoundedRectangle(cornerRadius: 12)

    var body: some View {
        // Eager rows keep the gesture alive if the original slot scrolls offscreen.
        VStack(spacing: gap) {
            ForEach(0..<(items.count / 4 + 1), id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(0..<4, id: \.self) { column in
                        let index = row * 4 + column - 1
                        if index < 0 {
                            add
                        } else if items.indices.contains(index) {
                            card(items[index], index: index)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: height)
                        }
                    }
                }.zIndex(containsSource(row) ? 1 : 0)
            }
        }.onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("categoryScroll"))
        } action: { value in
            frame = value
            if source != nil { updateTarget(finger, in: value) }
        }.task(id: source) {
            guard source != nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                let step: CGFloat = finger.y < header + 96 ? -18 : (finger.y > viewport - 96 ? 18 : 0)
                if step != 0 { scroll.scrollTo(y: max(0, offset + step)) }
            }
        }
        .onChange(of: touching) { _, down in if !down { reset() } }
        .onChange(of: items) { _, _ in reset() }
    }

    private func containsSource(_ row: Int) -> Bool {
        guard let source else { return false }
        return (0..<4).contains { column in
            let index = row * 4 + column - 1
            return items.indices.contains(index) && items[index].recordID == source
        }
    }
    private func reset() {
        source = nil
        over = nil
        translation = .zero
    }
    private func updateTarget(_ point: CGPoint, in bounds: CGRect) {
        guard bounds.width > 3 * gap, bounds.contains(point) else { return }
        let stride = (bounds.width + gap) / 4
        let x = point.x - bounds.minX
        let y = point.y - bounds.minY
        let col = Int(x / stride)
        let row = Int(y / (height + gap))
        guard x - CGFloat(col) * stride <= stride - gap,
            y - CGFloat(row) * (height + gap) <= height
        else { return }
        let index = row * 4 + col - 1
        if items.indices.contains(index) { over = items[index].recordID }
    }
    private func gesture(_ key: String) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("categoryScroll"))
            .updating($touching) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if source == nil {
                    source = key
                    over = key
                    startOffset = offset
                }
                finger = value.location
                translation = value.translation
                updateTarget(finger, in: frame)
            }.onEnded { value in
                defer { reset() }
                guard source == key else { return }
                updateTarget(value.location, in: frame)
                if let over, over != key {
                    state.submit(.move(key, over: over, onlyUngrouped: state.onlyUngrouped))
                }
            }
    }

    private var add: some View {
        Button {
            state.openCategory()
        } label: {
            VStack(spacing: 8) {
                LedgerIcon("Plus", 20).foregroundStyle(.white).frame(width: 32, height: 32)
                    .background(Color(0x10b981), in: Circle())
                Text("添加").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.pair(0x047857, 0x34d399))
            }.frame(maxWidth: .infinity).frame(height: height)
                .background(Color.pair(0xecfdf5, 0x022c22), in: shape)
                .overlay(shape.strokeBorder(Color.pair(0xa7f3d0, 0x065f46))).smallShadow()
        }
    }

    @ViewBuilder private func card(_ item: Fields, index: Int) -> some View {
        let key = item.recordID
        let moving = source == key
        let hovered = over == key && !moving
        if state.sorting {
            content(item)
                .overlay(alignment: .topLeading) {
                    Text("\(index+1)").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.secondaryInk)
                        .padding(.horizontal, 4).frame(minWidth: 24, minHeight: 24)
                        .background(Color.disc, in: Capsule()).padding(8)
                }
                .overlay(shape.fill(hovered ? accent.opacity(0.05) : .clear))
                .overlay(shape.strokeBorder(accent.opacity(moving ? 0.6 : (hovered ? 0.4 : 0)), lineWidth: 2))
                .shadow(color: moving ? .black.opacity(0.15) : .clear, radius: 12, y: 6)
                .opacity(moving ? 0.95 : 1).scaleEffect(moving ? 1.03 : 1)
                .offset(
                    x: moving ? translation.width : 0, y: moving ? translation.height + offset - startOffset : 0
                )
                .zIndex(moving ? 2 : 0)
                .highPriorityGesture(gesture(key))
                .accessibilityElement(children: .combine)
                .accessibilityAdjustableAction { direction in
                    let next = index + (direction == .increment ? 1 : -1)
                    if items.indices.contains(next) {
                        state.submit(.move(key, over: items[next].recordID, onlyUngrouped: state.onlyUngrouped))
                    }
                }
        } else {
            Button {
                state.openCategory(item)
            } label: {
                content(item).overlay(alignment: .bottom) {
                    Text("编辑").font(.system(size: 10)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4).background(accent, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 3).offset(y: 8)
                }
            }.overlay(alignment: .topTrailing) {
                Button {
                    state.ask(.remove(key))
                } label: {
                    LedgerIcon("X", 14).foregroundStyle(.white).frame(width: 28, height: 28)
                        .background(Color.negative, in: Circle()).shadow(
                            color: .black.opacity(0.12), radius: 4, y: 3)
                }.offset(x: 8, y: -8).accessibilityLabel("删除\(item["name"]?.string ?? "")")
            }
        }
    }

    private func content(_ item: Fields) -> some View {
        VStack(spacing: 8) {
            LedgerIcon(item["icon"]?.string ?? "Circle", 16).foregroundStyle(accent)
                .frame(width: 32, height: 32).background(Color.disc, in: Circle())
            Text(item["name"]?.string ?? "").font(.system(size: 12)).lineLimit(1)
            if trading {
                let draft = CategoryDraft(type: "trade", original: item)
                Text(
                    "\(draft.cardKey ? "卡密" : "普通") · 买 \(draft.buyRate)% \(draft.buyCurrency) / 卖 \(draft.sellRate)% \(draft.sellCurrency)"
                )
                .font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                .multilineTextAlignment(.center).minimumScaleFactor(0.75).lineLimit(5)
            }
            if state.sorting {
                HStack(spacing: 4) {
                    LedgerIcon("GripVertical", 12)
                    Text("拖动").font(.system(size: 10)).lineLimit(1)
                }.foregroundStyle(accent).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(accent.opacity(0.1), in: Capsule()).fixedSize()
            }
        }.padding(.horizontal, 6).frame(minWidth: 0, maxWidth: .infinity).frame(height: height)
            .background(Color.card, in: shape).overlay(shape.strokeBorder(Color.border)).smallShadow()
            .contentShape(Rectangle())
    }
}
