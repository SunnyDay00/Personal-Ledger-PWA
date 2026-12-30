import LedgerCore
import SwiftUI

struct LedgerManagementView: View {
    let model: LedgerHomeModel
    let cards: [LedgerCardData]
    let safe: EdgeInsets
    @State private var removal: LedgerRemoval?
    @State private var scroll = ScrollPosition(edge: .top)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                LazyVStack(spacing: 16) {
                    if model.ledgerDraft.expanded {
                        LedgerCreateForm(model: model)
                            .padding(.horizontal, 4).transition(.opacity)
                    }
                    ForEach(cards) { card in
                        LedgerCardView(card: card, active: card.id == model.currentLedgerID, accent: accent) {
                            if model.switchBook(card.id) { model.play(.click) }
                        } remove: {
                            removal = model.removalRequest(for: card.ledger)
                        }
                    }
                    if cards.isEmpty {
                        VStack(spacing: 8) {
                            LedgerIcon("BookOpen", 48).opacity(0.5)
                            Text("暂无账本").font(.system(size: 16))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 80)
                        .foregroundStyle(Color(0x9ca3af))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, safe.top + 72)
                .padding(.bottom, 128)
            }
            .scrollIndicators(.hidden)
            .scrollPosition($scroll)
            .onChange(of: model.ledgerDraft.expanded) { _, open in
                if open { scroll.scrollTo(edge: .top) }
            }
            .scrollDismissesKeyboard(.interactively)
            header
        }
        .background(Color.page)
        .disabled(model.saving)
        .alert(
            "确定要删除账本 \"\(removal?.name ?? "")\" 吗？该操作不可恢复。",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal
        ) { request in
            Button("取消", role: .cancel) {}
            Button("确定", role: .destructive) {
                Task { await model.removeLedger(request) }
            }
        }
    }

    private var header: some View {
        Text("账本管理").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity).frame(height: 56)
            .overlay(alignment: .trailing) {
                Button {
                    model.play(.click)
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        model.ledgerDraft.expanded.toggle()
                    }
                } label: {
                    LedgerIcon(model.ledgerDraft.expanded ? "X" : "Plus", 24)
                        .foregroundStyle(accent).padding(8).contentShape(Rectangle())
                }
                .accessibilityLabel(model.ledgerDraft.expanded ? "关闭新建账本" : "新建账本")
                .padding(.trailing, 16)
            }
            .padding(.top, safe.top)
            .background(Color.page.opacity(0.8)).background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Color.ink.opacity(0.05).frame(height: 1) }
    }
}

private struct LedgerCreateForm: View {
    @Bindable var model: LedgerHomeModel
    @FocusState private var focused: Bool
    private var accent: Color { Color(uiColor: model.tint) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("新建账本名称")
            HStack(spacing: 8) {
                TextField("例如：家庭账本", text: $model.ledgerDraft.name)
                    .focused($focused)
                    .font(.system(size: 16)).foregroundStyle(Color.ink)
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(Color.disc, in: shape)
                    .overlay(shape.stroke(focused ? accent.opacity(0.5) : .clear, lineWidth: 2))
                    .submitLabel(.done)
                    .onSubmit { focused = false }
                Button {
                    focused = false
                    Task { await model.addLedger() }
                } label: {
                    Text("添加").font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 40).background(accent, in: shape)
                }
                .disabled(!model.ledgerDraft.canAdd || model.saving)
                .opacity(model.ledgerDraft.canAdd ? 1 : 0.5)
            }
            HStack(spacing: 8) {
                kind(.accounting, "记账本")
                kind(.trading, "买卖本")
            }.padding(.vertical, 12)
            label("显示货币")
            currencyPicker
        }
        .padding(16).originalCard(border: Color.ink.opacity(0.05))
        .task {
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(0x6b7280)).frame(height: 16).padding(.bottom, 8)
    }

    private func kind(_ value: LedgerKind, _ label: String) -> some View {
        let active = model.ledgerDraft.kind == value
        return Button {
            model.ledgerDraft.kind = value
        } label: {
            Text(label).font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Color.white : .ink)
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(active ? accent : Color.pair(0xf9fafb, 0x27272a), in: shape)
                .overlay(shape.strokeBorder(active ? accent : Color.border))
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var currencyPicker: some View {
        let code = model.ledgerDraft.currency
        return Menu {
            Picker("显示货币", selection: $model.ledgerDraft.currency) {
                ForEach(LedgerCurrencies.ordered, id: \.key) { item in
                    Text("\(item.key) · \(item.value)").tag(item.key)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack {
                Text("\(code) · \(LedgerCurrencies.names[code] ?? "")").font(.system(size: 16))
                Spacer()
                LedgerIcon("ChevronDown", 14).foregroundStyle(Color.secondaryInk)
            }
            .foregroundStyle(Color.ink).padding(.horizontal, 16).frame(height: 40)
            .background(Color.disc, in: shape)
        }
        .accessibilityLabel("显示货币")
        .accessibilityValue(code)
    }
}
