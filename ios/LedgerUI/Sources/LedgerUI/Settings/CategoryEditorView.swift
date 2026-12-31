import LedgerCore
import SwiftUI

struct CategoryIconTab: Decodable, Identifiable, Sendable {
    struct Icon: Decodable, Sendable {
        let name: String
        let label: String
    }
    let id: String
    let label: String
    let icons: [Icon]
    static let tabs: [Self] = {
        guard let url = Bundle.module.url(forResource: "CategoryIcons", withExtension: "json"),
            let bytes = try? Data(contentsOf: url),
            let groups = try? JSONDecoder().decode([CategoryIconTab].self, from: bytes)
        else { return [] }
        return [CategoryIconTab(id: "all", label: "全部", icons: groups.flatMap(\.icons))] + groups
    }()
}

private struct CategoryIconPicker: View {
    @Binding var value: String
    let accent: Color
    @State private var selected = "all"
    var body: some View {
        let groups = CategoryIconTab.tabs
        VStack(alignment: .leading, spacing: 16) {
            ChipRows {
                ForEach(groups) { tab in
                    let active = tab.id == selected
                    Button {
                        selected = tab.id
                    } label: {
                        Text(tab.label).font(.system(size: 12, weight: .medium)).foregroundStyle(
                            active ? Color.white : .secondaryInk
                        )
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(active ? accent : Color.disc, in: RoundedRectangle(cornerRadius: 12))
                    }.fixedSize().accessibilityAddTraits(active ? .isSelected : [])
                }
            }.accessibilityElement(children: .contain).accessibilityLabel("分类图标")
            let icons = groups.first(where: { $0.id == selected })?.icons ?? []
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: 6), spacing: 12
            ) {
                ForEach(icons, id: \.name) { item in
                    let active = item.name == value
                    let shape = RoundedRectangle(cornerRadius: 16)
                    Button {
                        value = item.name
                    } label: {
                        LedgerIcon(item.name, 24).foregroundStyle(active ? Color.white : .secondaryInk)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(active ? accent : Color.pair(0xf9fafb, 0x27272a), in: shape)
                            .overlay(
                                shape.strokeBorder(active ? accent.opacity(0.2) : Color.pair(0xf3f4f6, 0x3f3f46))
                            )
                            .shadow(color: active ? .black.opacity(0.1) : .clear, radius: 8, y: 5)
                    }.accessibilityLabel(item.label).accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
    }
}

struct CategoryEditorView: View {
    @Binding var draft: CategoryDraft
    let locked: Bool
    let accent: Color
    @FocusState private var focused: Bool
    private var fill: Color { Color.pair(0xf9fafb, 0x27272a) }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                LedgerIcon(draft.icon, 24).foregroundStyle(accent).frame(width: 44, height: 44)
                    .background(Color.active, in: Circle()).smallShadow()
                TextField("分类名称", text: $draft.name).font(.system(size: 16)).focused($focused)
                    .submitLabel(.done).onSubmit { focused = false }
            }.padding(12).background(fill, in: RoundedRectangle(cornerRadius: 16))
            if draft.type == "trade" {
                itemType
                HStack(spacing: 12) {
                    fee("买入手续费 %", $draft.buyRate)
                    fee("卖出手续费 %", $draft.sellRate)
                }
                HStack(spacing: 12) {
                    currency("买入货币", $draft.buyCurrency)
                    currency("卖出货币", $draft.sellCurrency)
                }
            }
            CategoryIconPicker(value: $draft.icon, accent: accent)
        }.onAppear { focused = true }
    }
    private var itemType: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("物品类型").font(.system(size: 12))
                Spacer()
                if locked { Text("已有交易后不可切换").font(.system(size: 11)) }
            }.foregroundStyle(Color.secondaryInk)
            HStack(spacing: 0) {
                ForEach([false, true], id: \.self) { card in
                    let selected = draft.cardKey == card
                    Button {
                        draft.cardKey = card
                    } label: {
                        Text(card ? "卡密" : "普通物品").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(selected ? Color.ink : .secondaryInk)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(selected ? Color.active : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }.accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(4).background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
                .disabled(locked).opacity(locked ? 0.6 : 1)
        }
    }

    private func fee(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
            TextField(title, text: value).font(.system(size: 14)).keyboardType(.decimalPad)
                .padding(.horizontal, 12).frame(height: 44).background(
                    fill, in: RoundedRectangle(cornerRadius: 12))
        }.frame(minWidth: 0, maxWidth: .infinity)
    }

    private func currency(_ title: String, _ value: Binding<String>) -> some View {
        let code = value.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
            Menu {
                Picker(title, selection: value) {
                    ForEach(LedgerCurrencies.ordered, id: \.key) { item in
                        Text("\(item.key) · \(item.value)").tag(item.key)
                    }
                }.pickerStyle(.inline)
            } label: {
                Text("\(code) · \(LedgerCurrencies.names[code] ?? "")").font(.system(size: 14))
                    .lineLimit(1).foregroundStyle(Color.ink)
                    .padding(.horizontal, 12).frame(
                        minWidth: 0, maxWidth: .infinity, minHeight: 44, alignment: .leading
                    )
                    .background(fill, in: RoundedRectangle(cornerRadius: 12))
            }.accessibilityLabel(title).accessibilityValue(code)
        }.frame(minWidth: 0, maxWidth: .infinity)
    }
}
