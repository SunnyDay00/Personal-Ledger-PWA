import LedgerCore
import SwiftUI
import UIKit

struct BookEditorView: View {
    let model: LedgerHomeModel
    @Bindable var state: BookSettingsModel
    let safe: EdgeInsets
    private var accent: Color { Color(uiColor: model.tint) }
    private var editing: Bool { state.form.original != nil }

    var body: some View {
        Group {
            if editing {
                ZStack {
                    Color.black.opacity(0.3).background(.ultraThinMaterial)
                    ViewThatFits(in: .vertical) {
                        editContent.fixedSize(horizontal: false, vertical: true)
                        ScrollView { editContent }.scrollDismissesKeyboard(.interactively)
                    }.frame(maxWidth: 320).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                        .padding(16).padding(.top, safe.top).padding(.bottom, safe.bottom)
                }
            } else {
                VStack(spacing: 0) {
                    header
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            nameField
                            VStack(alignment: .leading, spacing: 12) {
                                label("主题颜色", heading: true)
                                swatches
                            }
                            currency
                            kindSelector
                        }.padding(.horizontal, 16).padding(.vertical, 20)
                            .frame(maxWidth: 576).frame(maxWidth: .infinity)
                            .padding(.bottom, safe.bottom + 32)
                    }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
                }.background(Color.page)
            }
        }.disabled(state.busy || model.saving).accessibilityAddTraits(.isModal)
    }

    private func save() {
        Task { await state.save() }
    }
    private var header: some View {
        ZStack {
            Text("新建账本").font(.system(size: 16, weight: .semibold))
            HStack {
                Button("取消", action: state.cancel).font(.system(size: 14, weight: .medium))
                Spacer()
                Button("保存", action: save).font(.system(size: 14, weight: .semibold))
            }.foregroundStyle(accent).padding(.horizontal, 16)
        }.frame(height: 56).padding(.top, safe.top)
            .background(Color.page.opacity(0.9)).background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
    }

    private var editContent: some View {
        VStack(spacing: 0) {
            Text("编辑账本").font(.system(size: 18, weight: .bold)).padding(.bottom, 16)
            nameField.padding(.bottom, 16)
            swatches.padding(.bottom, 24)
            currency.padding(.bottom, 20)
            HStack(spacing: 8) {
                ForEach(LedgerKind.allCases, id: \.self) { kind in
                    typeButton(kind)
                }
            }.disabled(state.locked).opacity(state.locked ? 0.5 : 1)
            if state.locked {
                Text("已有记录后不能修改账本类型").font(.system(size: 10))
                    .foregroundStyle(Color.secondaryInk).padding(.top, 8)
            }
            HStack(spacing: 12) {
                Button(action: state.cancel) {
                    Text("取消").frame(maxWidth: .infinity, minHeight: 40)
                        .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
                }
                Button(action: save) {
                    Text("保存").foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 40)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12))
                }
            }.font(.system(size: 14, weight: .medium)).padding(.top, 20)
        }.padding(20)
    }

    private func label(_ text: String, heading: Bool = false) -> some View {
        Text(text).font(.system(size: 12, weight: heading ? .semibold : .medium))
            .tracking(heading ? 0.6 : 0).foregroundStyle(Color.secondaryInk).padding(.leading, 4)
    }
    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: editing ? 12 : 16)
        return content().font(.system(size: editing ? 14 : 16))
            .foregroundStyle(Color.ink).padding(.horizontal, editing ? 12 : 16)
            .frame(maxWidth: .infinity, minHeight: editing ? 44 : 52, alignment: .leading)
            .background(editing ? Color.disc : .card, in: shape)
            .overlay(shape.strokeBorder(editing ? .clear : Color.border))
    }
    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !editing { label("账本名称") }
            field { TextField("账本名称", text: $state.form.name) }
        }
    }
    private var swatches: some View {
        let size: CGFloat = editing ? 24 : 32
        let gap: CGFloat = editing ? 8 : 12
        let columns = [GridItem(.adaptive(minimum: size, maximum: size), spacing: gap)]
        let width = 8 * size + 7 * gap
        return LazyVGrid(columns: columns, alignment: .leading, spacing: gap) {
            ForEach(LedgerEditor.themes, id: \.self) { hex in
                let active = state.form.theme == hex
                let outline = editing ? Color.pair(0x9ca3af, 0xa1a1aa) : Color.pair(0x6b7280, 0xd4d4d8)
                let inactive = editing ? Color.clear : Color.pair(0xffffff, 0x3f3f46).opacity(0.8)
                Button {
                    state.form.theme = hex
                } label: {
                    Circle().fill(Color(Int(hex.dropFirst(), radix: 16) ?? 0x007aff))
                        .overlay(Circle().strokeBorder(active ? outline : inactive, lineWidth: 2))
                        .frame(width: size, height: size).smallShadow().scaleEffect(
                            active ? (editing ? 1.25 : 1.1) : 1)
                }.accessibilityLabel("选择颜色 \(hex)").accessibilityAddTraits(active ? .isSelected : [])
            }
        }.frame(maxWidth: width)
    }
    private var currency: some View {
        let code = state.form.currency
        return VStack(alignment: .leading, spacing: editing ? 4 : 8) {
            label("显示货币")
            Menu {
                Picker("显示货币", selection: $state.form.currency) {
                    ForEach(LedgerCurrencies.ordered, id: \.key) { item in
                        Text("\(item.key) · \(item.value)").tag(item.key)
                    }
                }.pickerStyle(.inline)
            } label: {
                field {
                    HStack {
                        Text("\(code) · \(LedgerCurrencies.names[code] ?? "")")
                        Spacer()
                        LedgerIcon("ChevronDown", 14).foregroundStyle(Color.secondaryInk)
                    }
                }
            }.accessibilityLabel("显示货币").accessibilityValue(code)
        }
    }
    private var kindSelector: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("账本类型", heading: true)
            Text("选择后会生成对应的分类和录入方式。").font(.system(size: 12))
                .foregroundStyle(Color.secondaryInk).padding(.leading, 4).padding(.top, 4)
            HStack(spacing: 0) {
                ForEach(LedgerKind.allCases, id: \.self) { kind in typeButton(kind) }
            }.padding(4).background(Color.disc, in: RoundedRectangle(cornerRadius: 16)).padding(.top, 12)
            LedgerTypeIntro(kind: state.form.kind, accent: accent).padding(.top, 16)
        }
    }
    private func typeButton(_ kind: LedgerKind) -> some View {
        let active = state.form.kind == kind
        let shape = RoundedRectangle(cornerRadius: editing ? 12 : 13.6)
        let fill = editing ? (active ? accent : Color.pair(0xf9fafb, 0x27272a)) : (active ? Color.card : .clear)
        let foreground = editing ? (active ? Color.white : .ink) : (active ? accent : .secondaryInk)
        return Button {
            state.form.kind = kind
        } label: {
            HStack(spacing: 8) {
                Text(kind == .accounting ? "记账本" : "买卖本")
                if !editing && active { LedgerIcon("CheckCircle2", 16) }
            }.font(.system(size: editing ? 12 : 14, weight: editing ? .medium : .semibold))
                .foregroundStyle(foreground).frame(maxWidth: .infinity, minHeight: editing ? 34 : 44)
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(editing ? (active ? accent : Color.border) : .clear))
                .contentShape(Rectangle())
        }.accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct LedgerTypeIntro: View {
    let kind: LedgerKind
    let accent: Color
    @Environment(\.colorScheme) private var scheme
    private var trading: Bool { kind == .trading }
    private var illustration: UIImage? {
        let name = "ledger-type-\(kind.rawValue)-\(scheme == .dark ? "dark" : "light")"
        guard let file = Bundle.module.url(forResource: name, withExtension: "webp", subdirectory: "LedgerTypes")
        else { return nil }
        return UIImage(contentsOfFile: file.path)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        VStack(spacing: 0) {
            Color.clear.aspectRatio(3.0 / 2, contentMode: .fit)
                .overlay {
                    if let image = illustration {
                        Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true)
                    }
                }.clipped()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(trading ? "买卖本" : "记账本").font(.system(size: 16, weight: .semibold))
                        Text(trading ? "按类目记录买入、卖出、库存数量和手续费。" : "按收入 / 支出管理日常流水、预算和分类统计。")
                            .font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.secondaryInk)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    LedgerIcon("Check", 16).foregroundStyle(.white).frame(width: 28, height: 28).background(
                        accent, in: Circle())
                }
                Text(trading ? "适合库存商品、收藏品、二手交易和需要限制可卖数量的场景。" : "适合家庭开销、工资收入、旅行账单和长期预算管理。")
                    .padding(.top, 12)
                Text(trading ? "创建后自动生成买卖类目，买入增加库存，卖出按现有数量校验。" : "创建后自动生成收入、支出分类，录入方式保持传统记账流程。")
                    .foregroundStyle(Color.secondaryInk).padding(.top, 6)
            }.font(.system(size: 12)).lineSpacing(5).padding(16)
        }.background(Color.pair(0xffffff, 0x050b12)).clipShape(shape)
            .overlay(shape.strokeBorder(scheme == .dark ? Color(0x334155) : .border)).smallShadow()
    }
}
