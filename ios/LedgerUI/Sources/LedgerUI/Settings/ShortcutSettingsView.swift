import LedgerCore
import SwiftUI

struct ShortcutRows: View {
    @Bindable var state: ShortcutModel
    let accent: Color
    private let destructiveFill = Color.pair(0xfef2f2, 0x361719)

    var body: some View {
        let actions = state.actions
        VStack(spacing: 0) {
            if actions.isEmpty {
                Text("暂无快捷方式").font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            ForEach(actions, id: \.order) { item in
                HStack(alignment: .top, spacing: 12) {
                    details(item)
                    HStack(spacing: 4) {
                        control("ChevronUp", "上移快捷方式", disabled: item.order == 0) {
                            state.move(item, delta: -1)
                        }
                        control("ChevronDown", "下移快捷方式", disabled: item.order == actions.count - 1) {
                            state.move(item, delta: 1)
                        }
                        control("Trash2", "删除快捷方式", destructive: true) {
                            state.deleting = .init(id: item.id, expected: actions)
                        }
                    }.fixedSize()
                }.padding(16)
                if item.order < actions.count - 1 || state.canCreate {
                    Color.disc.frame(height: 1)
                }
            }
            if state.canCreate {
                Button {
                    state.open()
                } label: {
                    HStack(spacing: 8) {
                        LedgerIcon("Plus", 16)
                        Text("新建快捷方式").font(.system(size: 14, weight: .medium))
                    }.foregroundStyle(accent).frame(maxWidth: .infinity).padding(16).contentShape(Rectangle())
                }
            }
        }
        .disabled(state.disabled)
        .alert(item: $state.deleting) { request in
            Alert(
                title: Text("删除这个快捷方式？"), primaryButton: .cancel(Text("取消")),
                secondaryButton: .destructive(Text("确定")) {
                    Task { await state.apply(.delete(id: request.id), expected: request.expected) }
                })
        }
    }

    private func details(_ item: LedgerShortcut) -> some View {
        let ledger = state.book(item.ledgerID)
        let name = ledger?["name"]?.string ?? ""
        let label = LedgerShortcut.label(ledger, type: item.type)
        let fallback = LedgerShortcut.defaultTitle(ledger, type: item.type)
        return Button {
            state.open(item)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.title.isEmpty ? fallback : item.title).font(.system(size: 14, weight: .medium))
                    if ledger == nil {
                        Text("失效").font(.system(size: 10)).foregroundStyle(Color.negative)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(destructiveFill, in: Capsule()).fixedSize()
                    }
                }.frame(minHeight: 20)
                Text("\(name.isEmpty ? "账本已删除" : name) · \(label)")
                    .font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(minHeight: 16)
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
    }

    private func control(
        _ icon: String, _ label: String, disabled: Bool = false,
        destructive: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            LedgerIcon(icon, 16).foregroundStyle(destructive ? Color.negative : Color.secondaryInk)
                .frame(width: 32, height: 32).background(destructive ? destructiveFill : Color.disc, in: Circle())
        }.accessibilityLabel(Text(label)).disabled(disabled).opacity(disabled ? 0.3 : 1)
    }
}

struct ShortcutEditor: View {
    @Bindable var state: ShortcutModel
    let accent: Color
    @FocusState private var focused: Bool
    @State private var formHeight: CGFloat?
    private let field = RoundedRectangle(cornerRadius: 12)
    private let fill = Color.pair(0xf9fafb, 0x27272a)

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.4).background(.ultraThinMaterial).ignoresSafeArea()
                .onTapGesture { state.dismiss() }
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        Button("取消") { state.dismiss() }
                            .foregroundStyle(Color.secondaryInk).font(.system(size: 14, weight: .medium))
                        Spacer()
                        Text(state.editingID == nil ? "新建快捷方式" : "编辑快捷方式")
                            .font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Button("保存") { Task { await state.save() } }
                            .foregroundStyle(accent).font(.system(size: 14, weight: .semibold))
                    }.frame(minHeight: 24)
                    fieldGroup("名称") {
                        TextField("", text: $state.title).focused($focused).accessibilityLabel("名称")
                            .font(.system(size: 14)).frame(minHeight: 20)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(fill, in: field)
                            .overlay(field.strokeBorder(focused ? accent : Color.border))
                    }
                    fieldGroup("账本") { ledgerMenu }
                    fieldGroup("动作") {
                        HStack(spacing: 0) {
                            option("expense")
                            option("income")
                        }.padding(4).background(Color.disc, in: field)
                    }
                }.padding(16)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        formHeight = $0
                    }
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: 448, maxHeight: formHeight)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.16), radius: 16, y: 8).padding(16)
        }.disabled(state.disabled).accessibilityAddTraits(.isModal)
    }

    private func fieldGroup<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(minHeight: 16)
            content()
        }
    }

    private var ledgerMenu: some View {
        Menu {
            ForEach(state.books, id: \.recordID) { book in
                Button {
                    state.select(ledgerID: book.recordID)
                } label: {
                    let name = book["name"]?.string ?? ""
                    if book.recordID == state.ledgerID {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack {
                Text(state.ledger?["name"]?.string ?? "请选择账本").font(.system(size: 14)).lineLimit(1)
                Spacer()
                LedgerIcon("ChevronDown", 16).foregroundStyle(Color.secondaryInk)
            }.frame(minHeight: 20).padding(.horizontal, 12).padding(.vertical, 8)
                .background(fill, in: field).overlay(field.strokeBorder(Color.border)).contentShape(Rectangle())
        }.accessibilityHint("选择账本")
    }

    private func option(_ type: String) -> some View {
        let selected = state.type == type
        return Button {
            state.select(type: type)
        } label: {
            Text(LedgerShortcut.label(state.ledger, type: type)).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.ink : Color.secondaryInk)
                .frame(maxWidth: .infinity, minHeight: 20).padding(.vertical, 8)
                .background {
                    if selected { RoundedRectangle(cornerRadius: 8).fill(Color.active).smallShadow() }
                }.contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}
