import LedgerCore
import SwiftUI

struct CategorySettingsView: View {
    let model: LedgerHomeModel
    @Bindable var state: CategorySettingsModel
    let safe: EdgeInsets
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var offset: CGFloat = 0
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    if let data = state.catalog, data.id == model.currentLedgerID {
                        summary(data)
                        if data.items.isEmpty {
                            command("初始化默认分类", accent) { state.ask(.initialize) }
                        }
                        if !data.trading && !data.groups.isEmpty {
                            command("删除所有分类组", .negative) { state.present(.removeAll) }
                        }
                        if data.hasDuplicates {
                            command("检测到重复分类 - 点击清理", Color(0xea580c)) { state.ask(.clean) }
                        }
                        if !data.trading { groups(data) }
                        controls(data)
                        let visible = data.categories(state.type, ungrouped: state.onlyUngrouped)
                        VStack(alignment: .leading, spacing: 8) {
                            if state.onlyUngrouped {
                                Text("仅显示未归属分类组的分类 · \(visible.count) 个").font(.system(size: 12)).foregroundStyle(
                                    accent)
                            }
                            Text(state.sorting ? "排序模式：按住分类卡片拖动排序" : "删除模式：点击红色 × 删除，点击分类可编辑")
                                .font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
                            CategoryGrid(
                                state: state, items: visible, trading: data.trading, accent: accent,
                                scroll: $scroll, offset: offset, viewport: proxy.size.height, header: safe.top + 56
                            )
                            .id(data.id + ":" + state.type + ":\(state.sorting):\(state.onlyUngrouped)")
                            if state.onlyUngrouped && visible.isEmpty {
                                Text("当前类型的分类均已归属分类组").font(.system(size: 14))
                                    .foregroundStyle(Color.secondaryInk).frame(maxWidth: .infinity).padding(
                                        .vertical, 24)
                            }
                        }.padding(.top, -8)
                    } else if state.loadFailed {
                        Button("分类读取失败，点此重试") {
                            Task {
                                await model.refresh()
                                await state.load()
                            }
                        }
                        .foregroundStyle(accent)
                    } else {
                        ProgressView()
                    }
                }.padding(.horizontal, 16).padding(.top, safe.top + 72 + 16).padding(.bottom, safe.bottom + 96)
                    .disabled(state.busy || model.saving)
            }.scrollIndicators(.hidden).scrollPosition($scroll)
                .coordinateSpace(name: "categoryScroll")
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentOffset.y + $0.contentInsets.top
                } action: { _, value in
                    offset = value
                }
        }
        .alert(item: $state.confirmation) { request in
            Alert(
                title: Text(request.message), primaryButton: .cancel(Text("取消")),
                secondaryButton: .default(Text("确定")) { state.submit(request.action) })
        }
    }

    private func summary(_ catalog: CategoryCatalog) -> some View {
        let hex = catalog.book["themeColor"]?.string ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Color(Int(hex.dropFirst(), radix: 16) ?? 0x007aff)).frame(width: 10, height: 10)
                Text(catalog.book["name"]?.string ?? "当前账本").lineLimit(1)
                    .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Text(catalog.trading ? "买卖本" : "记账本").font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                    .padding(.horizontal, 8).padding(.vertical, 2).background(Color.disc, in: Capsule())
            }
            Text("分类管理仅作用于当前账本。如需管理其他账本，请先切换到对应账本。")
                .font(.system(size: 12)).lineSpacing(5).foregroundStyle(Color.secondaryInk)
        }.padding(16).originalCard()
    }

    private func command(_ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button(action: action) {
            Text(label).font(.system(size: 14, weight: .medium)).foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 44).background(color.opacity(0.1), in: shape)
                .overlay(shape.strokeBorder(color.opacity(0.2)))
        }
    }

    private func groups(_ data: CategoryCatalog) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("分类组").font(.system(size: 14, weight: .semibold))
                    Text("自定义分组，在统计中按分组查看汇总。").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                }
                Spacer(minLength: 2)
                Button {
                    state.openGroup()
                } label: {
                    Text("新建分组").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 28).background(
                            accent, in: RoundedRectangle(cornerRadius: 12))
                }.fixedSize()
            }.padding(.bottom, 12)
            if data.groups.isEmpty { Text("暂无分组").font(.system(size: 12)).foregroundStyle(Color.secondaryInk) }
            VStack(spacing: 8) {
                ForEach(data.groups, id: \.recordID) { group in
                    let key = group.recordID
                    let title = group["name"]?.string ?? ""
                    let hidden = data.hidden.contains(key)
                    HStack(spacing: 4) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.system(size: 14, weight: .medium))
                            Text("\(data.members[key]?.count ?? 0) 个分类").font(.system(size: 11)).foregroundStyle(
                                Color.secondaryInk)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 8) {
                            icon("ChevronUp", "上移", .secondaryInk, disabled: group == data.groups.first) {
                                state.submit(.moveGroup(key, up: true))
                            }
                            icon("ChevronDown", "下移", .secondaryInk, disabled: group == data.groups.last) {
                                state.submit(.moveGroup(key, up: false))
                            }
                            icon("Edit2", "编辑分类组", accent) { state.openGroup(group) }
                            icon(
                                hidden ? "EyeOff" : "Eye", "\(hidden ? "开启":"关闭")“\(title)”在添加账目中的分组显示",
                                hidden ? .secondaryInk : accent
                            ) {
                                state.submit(.visibility(key))
                            }
                            icon("Trash2", "删除分类组", .negative) { state.ask(.removeGroups([key])) }
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.pair(0xf9fafb, 0x27272a), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }.padding(16).originalCard()
    }

    private func icon(
        _ name: String, _ title: String, _ color: Color, disabled: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { LedgerIcon(name, 16).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .foregroundStyle(color).opacity(disabled ? 0.3 : 1).disabled(disabled).accessibilityLabel(title)
    }

    private func controls(_ data: CategoryCatalog) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return HStack(spacing: 8) {
            if data.trading {
                Text("类目").frame(maxWidth: .infinity, minHeight: 36).background(Color.disc, in: shape)
            } else {
                CategoryTypeTabs(selection: $state.type)
                Button {
                    state.onlyUngrouped.toggle()
                } label: {
                    LedgerIcon("Filter", 16).foregroundStyle(state.onlyUngrouped ? Color.white : .secondaryInk)
                        .frame(width: 34, height: 34).background(
                            state.onlyUngrouped ? accent : Color.card, in: shape
                        )
                        .overlay(shape.strokeBorder(state.onlyUngrouped ? accent : .border))
                }.accessibilityLabel(state.onlyUngrouped ? "显示全部分类" : "只显示未归属分类组的分类")
                    .accessibilityAddTraits(state.onlyUngrouped ? .isSelected : [])
            }
            Button {
                state.sorting.toggle()
            } label: {
                Text(state.sorting ? "删除模式" : "排序模式")
                    .foregroundStyle(state.sorting ? Color.negative : .white)
                    .padding(.horizontal, 16).frame(height: 34).background(
                        state.sorting ? Color.negative.opacity(0.1) : accent, in: shape
                    )
                    .overlay(shape.strokeBorder(state.sorting ? Color.negative.opacity(0.2) : accent))
            }.fixedSize()
        }.font(.system(size: 14, weight: .medium))
    }
}

struct CategoryTypeTabs: View {
    @Binding var selection: String
    var counts: [String: Int] = [:]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(["expense", "income"], id: \.self) { key in
                let count = counts[key] ?? 0
                let active = key == selection
                Button {
                    selection = key
                } label: {
                    Text((key == "expense" ? "支出" : "收入") + (count > 0 ? "（\(count)）" : ""))
                        .font(.system(size: 14, weight: .medium)).lineLimit(1)
                        .foregroundStyle(active ? Color.ink : .secondaryInk).frame(
                            maxWidth: .infinity, minHeight: 32
                        )
                        .background(active ? Color.active : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(4).background(Color.pair(0xe5e7eb, 0x27272a), in: RoundedRectangle(cornerRadius: 12))
    }
}
