import LedgerCore
import SwiftUI

struct EntryCategories: View {
    let draft: EntryDraft
    @Binding var expanded: Set<String>
    let accent: Color
    let bottom: CGFloat
    let select: (Fields) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let sections = draft.sections
        VStack(alignment: .leading, spacing: 12) {
            if draft.selected == nil {
                Text("请选择分类，选择后输入金额").font(.system(size: 14))
                    .foregroundStyle(Color.secondaryInk).frame(minHeight: 20)
            }
            ForEach(sections.groups) { group in groupCard(group) }
            if !sections.others.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    if !sections.groups.isEmpty {
                        Text("其他分类").font(.system(size: 12))
                            .foregroundStyle(Color.secondaryInk).frame(height: 16)
                    }
                    grid(sections.others, grouped: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.top, .horizontal], 16).padding(.bottom, bottom + 24)
    }

    private func groupCard(_ group: EntryGroup) -> some View {
        let open = expanded.contains(group.id)
        let selected = group.members.first { $0.recordID == draft.categoryID }
        let shape = RoundedRectangle(cornerRadius: 16)
        return VStack(spacing: 0) {
            Button {
                if !expanded.insert(group.id).inserted { expanded.remove(group.id) }
            } label: {
                HStack(spacing: 12) {
                    Text(group.title).font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 0)
                    Text(selected.map { "已选 " + ($0["name"]?.string ?? "") } ?? "\(group.members.count) 个分类")
                        .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    LedgerIcon("ChevronDown", 16).foregroundStyle(Color.secondaryInk)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .lineLimit(1).frame(minHeight: 20).padding(12).contentShape(Rectangle())
            }
            .accessibilityValue(open ? "已展开" : "已收起")
            if open {
                Color.border.frame(height: 1)
                grid(group.members, grouped: true).padding(12)
            }
        }
        .animation(reduced ? nil : LedgerMotion.selection, value: open)
        .padding(1).background(Color.card, in: shape)
        .overlay(shape.strokeBorder(selected == nil ? Color.border : accent.opacity(0.3)))
    }

    private func grid(_ categories: [Fields], grouped: Bool) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: grouped ? 8 : 0), count: draft.columns),
            spacing: grouped ? 16 : 24
        ) {
            ForEach(categories, id: \.recordID) { item in
                let chosen = item.recordID == draft.categoryID
                let contrast = draft.highContrast
                let color = contrast ? Color.pair(0x111827, 0xf3f4f6) : Color.secondaryInk
                let disc = contrast ? Color.pair(0xe5e7eb, 0x3f3f46) : Color.disc
                Button {
                    select(item)
                } label: {
                    VStack(spacing: 8) {
                        LedgerIcon(item["icon"]?.string ?? "Circle", 20)
                            .foregroundStyle(chosen ? .white : color)
                            .frame(width: 48, height: 48)
                            .background(chosen ? accent : disc, in: Circle())
                            .shadow(color: chosen ? Color(0x3b82f6).opacity(0.3) : .clear, radius: 7, y: 5)
                            .scaleEffect(chosen ? 1.1 : 1)
                        Text(item["name"]?.string ?? "")
                            .font(.system(size: 10, weight: (chosen || contrast) ? .medium : .regular))
                            .foregroundStyle(chosen ? accent : color)
                            .lineLimit(1).frame(maxWidth: .infinity).frame(height: 15)
                    }
                    .animation(reduced ? nil : LedgerMotion.selection, value: chosen)
                }
                .buttonStyle(LedgerPressStyle(scale: 0.92))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}
