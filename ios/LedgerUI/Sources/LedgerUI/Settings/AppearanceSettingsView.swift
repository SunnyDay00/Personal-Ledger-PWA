import LedgerCore
import SwiftUI

extension SettingsView {
    @ViewBuilder var themeSettings: some View {
        let appearance = model.appearance
        let tint = Color(uiColor: model.tint)
        group("主题模式") {
            HStack(spacing: 12) {
                ForEach(LedgerAppearance.Mode.allCases, id: \.self) { mode in
                    let selected = mode == appearance.mode
                    Button {
                        state.changeAppearance(.mode(mode))
                    } label: {
                        Text(mode.title).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(selected ? tint : Color.ink)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(selected ? tint : Color.pair(0xe5e7eb, 0x3f3f46))
                            ).contentShape(Rectangle())
                    }.accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(16)
        }
        group("主题色") {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: 6),
                spacing: 12
            ) {
                ForEach(LedgerEditor.themes, id: \.self) { hex in
                    let selected = appearance.selectedColor == hex
                    Button {
                        state.changeAppearance(.color(hex))
                    } label: {
                        Circle().fill(Color(Int(hex.dropFirst(), radix: 16) ?? 0x007aff))
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if selected {
                                    Circle().stroke(Color.white, lineWidth: 2).padding(-1)
                                    Circle().stroke(Color.pair(0xd1d5db, 0x52525b), lineWidth: 2).padding(-3)
                                    LedgerIcon("Check", 20).foregroundStyle(.white)
                                }
                            }
                            .scaleEffect(selected ? 1.1 : 1)
                            .animation(.easeInOut(duration: 0.15), value: selected)
                            .contentShape(Circle())
                    }.accessibilityLabel("主题色 \(hex)").accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(16)
        }
    }

    var layoutSettings: some View {
        let layout = model.appearance.layout
        return group("键盘与网格") {
            VStack(spacing: 16) {
                layoutSlider("数字键盘高度", value: layout.height, suffix: "%", range: EntryLayout.heights) {
                    state.changeAppearance(.height($0))
                }
                layoutSlider("分类每行数量", value: layout.columns, suffix: " 个", range: EntryLayout.counts) {
                    state.changeAppearance(.columns($0))
                }
            }.padding(16)
        }
    }

    private func layoutSlider(
        _ title: String, value: Int, suffix: String, range: ClosedRange<Int>, set: @escaping (Int) -> Void
    ) -> some View {
        let label = "\(value)\(suffix)"
        return VStack(spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(label).foregroundStyle(Color.secondaryInk)
            }.font(.system(size: 14)).frame(minHeight: 20)
            Slider(
                value: Binding(get: { Double(value) }, set: { set(Int($0.rounded())) }),
                in: Double(range.lowerBound)...Double(range.upperBound), step: 1
            ).accessibilityLabel(title).accessibilityValue(label)
        }
    }
}
