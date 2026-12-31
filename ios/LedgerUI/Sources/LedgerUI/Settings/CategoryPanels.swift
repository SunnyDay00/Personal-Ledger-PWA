import LedgerCore
import SwiftUI

struct CategoryPanels: View {
    let model: LedgerHomeModel
    @Bindable var state: CategorySettingsModel
    let catalog: CategoryCatalog
    let safe: EdgeInsets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    private var slide: Bool { !reduceMotion && model.settings["enableAnimations"]?.flag == true }
    private var accent: Color { Color(uiColor: model.tint) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12) }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.4).background(.ultraThinMaterial).ignoresSafeArea()
                    .onTapGesture { if state.panel != .category { state.dismiss() } }
                if let panel = state.panel {
                    if panel == .removeAll {
                        deleteAll
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            sheet(panel).frame(height: min(geometry.size.height * 0.78, 680))
                                .background(
                                    Color.card,
                                    in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                                )
                                .contentShape(Rectangle())
                                .offset(y: slide && !appeared ? min(geometry.size.height * 0.78, 680) : 0)
                        }
                    }
                }
            }.disabled(state.busy)
        }.onAppear {
            withAnimation(slide ? .easeOut(duration: 0.22) : nil) { appeared = true }
        }.accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { state.dismiss() }
    }

    private var deleteAll: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("删除所有分类组？").font(.system(size: 16, weight: .semibold))
            Text("将删除“\(catalog.book["name"]?.string ?? "")”的 \(catalog.groups.count) 个分类组，无法撤销。分类和账目会保留。")
                .font(.system(size: 14)).foregroundStyle(Color.secondaryInk).lineSpacing(6).padding(.top, 12)
            error
            HStack(spacing: 12) {
                Button(action: state.dismiss) {
                    Text("取消").frame(maxWidth: .infinity, minHeight: 44).background(Color.disc, in: shape)
                }.keyboardShortcut(.cancelAction)
                Button {
                    state.submit(.removeGroups(catalog.groups.map(\.recordID)))
                } label: {
                    Text("确认删除").foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.negative, in: shape)
                }
            }.font(.system(size: 14, weight: .medium)).padding(.top, 20)
        }.padding(20).frame(maxWidth: 384)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.2), radius: 20, y: 12).padding(16)
    }

    @ViewBuilder private var error: some View {
        if let message = state.message {
            Text(message).font(.system(size: 12)).foregroundStyle(Color.negative).padding(.top, 8)
        }
    }

    private func sheet(_ panel: CategorySettingsModel.Panel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("取消", action: state.dismiss).font(.system(size: 16)).foregroundStyle(Color.secondaryInk)
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Text(title(panel)).font(.system(size: 18, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                saveButton(panel)
            }
            error
            ScrollView {
                switch panel {
                case .category:
                    let locked = (catalog.records[state.category.id ?? ""] ?? 0) > 0
                    CategoryEditorView(draft: $state.category, locked: locked, accent: accent)
                        .padding(.bottom, safe.bottom + 24)
                case .group:
                    groupEditor.padding(.bottom, safe.bottom + 24)
                case .transfer(let source):
                    transfer(source).padding(.bottom, max(20, safe.bottom))
                case .removeAll: EmptyView()
                }
            }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively).padding(.top, 16)
        }.padding(.horizontal, 20).padding(.top, 20)
    }
    private func title(_ panel: CategorySettingsModel.Panel) -> String {
        switch panel {
        case .category:
            if state.category.id != nil { return "编辑分类" }
            return "添加" + (catalog.trading ? "类目" : (state.type == "expense" ? "支出" : "收入")) + "分类"
        case .group: return state.group.id == nil ? "新建分类组" : "编辑分类组"
        case .transfer: return "转移分类"
        case .removeAll: return ""
        }
    }
    @ViewBuilder private func saveButton(_ panel: CategorySettingsModel.Panel) -> some View {
        Group {
            switch panel {
            case .category:
                Button(state.category.id == nil ? "完成" : "保存") { state.submit(.save(state.category)) }
            case .group:
                Button(state.busy ? "保存中…" : "保存") { state.submit(.group(state.group)) }
            case .transfer(let source):
                let allowed = catalog.targets(for: source).contains { $0.recordID == state.target }
                Button(state.busy ? "转移中…" : "转移并删除") { state.submit(.transfer(source, to: state.target)) }
                    .font(.system(size: 14, weight: .bold)).disabled(!allowed).opacity(allowed ? 1 : 0.4)
            case .removeAll: EmptyView()
            }
        }.foregroundStyle(accent).font(.system(size: 16, weight: .bold))
    }

    private var groupEditor: some View {
        let selected = Set(state.group.members)
        let items = catalog.categories(state.groupType)
        let counts = catalog.items.reduce(into: [String: Int]()) { tally, item in
            if selected.contains(item.recordID) { tally[item["type"]?.string ?? "", default: 0] += 1 }
        }
        return VStack(alignment: .leading, spacing: 0) {
            Text("分组名称").font(.system(size: 12)).foregroundStyle(Color.secondaryInk).padding(.leading, 4)
            TextField("如：吃喝、交通", text: $state.group.name)
                .font(.system(size: 14)).padding(.horizontal, 12).frame(height: 44)
                .background(Color.disc, in: shape).padding(.top, 4)
            Text("选择包含的分类 · 已选 \(selected.count) 个").font(.system(size: 12))
                .foregroundStyle(Color.secondaryInk).padding(.top, 16).padding(.bottom, 8)
            CategoryTypeTabs(selection: $state.groupType, counts: counts).padding(.bottom, 12)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8), count: 2), spacing: 8)
            {
                ForEach(items, id: \.recordID) { item in
                    member(item, selected: selected.contains(item.recordID))
                }
            }
            if items.isEmpty {
                Text(state.groupType == "expense" ? "暂无支出分类" : "暂无收入分类")
                    .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
            }
        }
    }

    private func member(_ item: Fields, selected: Bool) -> some View {
        let owner = catalog.owners[item.recordID]
        let unavailable = owner != nil && owner != state.group.id
        let group = unavailable ? catalog.groups.first { $0.recordID == owner } : nil
        let border = selected ? accent : Color.pair(0xe5e7eb, 0x27272a)
        return Button {
            state.toggle(item.recordID)
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4).fill(selected ? accent : Color.clear).frame(
                    width: 16, height: 16
                )
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? accent : Color.unchecked))
                .overlay { if selected { LedgerIcon("Check", 12).foregroundStyle(.white) } }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(item["name"]?.string ?? "").font(.system(size: 14)).lineLimit(1)
                        Text(item["type"] == .string("expense") ? "支出" : "收入").fixedSize()
                            .font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                    }
                    if let group {
                        Text("所属：\(group["name"]?.string ?? "")").font(.system(size: 10)).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(8).foregroundStyle(unavailable ? Color.secondaryInk : .ink)
                .background(unavailable ? Color.disc : (selected ? accent.opacity(0.05) : .clear), in: shape)
                .overlay(shape.strokeBorder(border)).contentShape(Rectangle())
        }.disabled(unavailable).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func transfer(_ source: String) -> some View {
        let name = catalog.items.first { $0.recordID == source }?["name"]?.string ?? "原分类"
        let count = catalog.rules[source] ?? 0
        let targets = catalog.targets(for: source)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "当前有 \(Text("\(catalog.records[source] ?? 0)").foregroundStyle(accent).fontWeight(.semibold)) 个账目使用“\(name)”分类。"
                )
                .font(.system(size: 14)).foregroundStyle(Color.ink)
                if count > 0 { Text("另有 \(count) 条自动记录规则使用该分类。") }
                Text("选择目标分类后，账目、分类组及自动记录规则会转移到目标分类，随后删除原分类。金额、日期和附件保持原样。")
            }.font(.system(size: 12)).lineSpacing(4).foregroundStyle(Color.secondaryInk)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.pair(0xf9fafb, 0x27272a), in: shape)
            Text("\(catalog.book["name"]?.string ?? "") · 选择同类型的目标分类").font(.system(size: 12))
                .foregroundStyle(Color.secondaryInk).padding(.top, 16).padding(.bottom, 8)
            LazyVStack(spacing: 8) {
                ForEach(targets, id: \.recordID) { item in
                    let selected = state.target == item.recordID
                    Button {
                        state.target = item.recordID
                        state.message = nil
                    } label: {
                        HStack(spacing: 12) {
                            Circle().strokeBorder(selected ? accent : Color.unchecked, lineWidth: selected ? 5 : 1)
                                .frame(width: 16, height: 16)
                            LedgerIcon(item["icon"]?.string ?? "Circle", 20).foregroundStyle(accent)
                            Text(item["name"]?.string ?? "").font(.system(size: 14))
                            Spacer(minLength: 0)
                        }.padding(12).background(selected ? accent.opacity(0.05) : Color.clear, in: shape)
                            .overlay(shape.strokeBorder(selected ? accent : .border)).contentShape(Rectangle())
                    }.accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if targets.isEmpty {
                Text("当前账本没有其他可转移的同类型分类，请取消后先添加目标分类。")
                    .font(.system(size: 14)).foregroundStyle(Color.secondaryInk).padding(.vertical, 16)
            }
        }
    }
}
