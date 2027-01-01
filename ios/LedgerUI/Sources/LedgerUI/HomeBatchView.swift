import LedgerCore
import SwiftUI

struct HomeSelection {
    var active = false
    var ids: Set<String> = []

    mutating func toggle(_ id: String) {
        if !ids.insert(id).inserted { ids.remove(id) }
    }
}

struct HomeBatchView: View {
    let model: LedgerHomeModel
    @Binding var selection: HomeSelection
    let book: HomeBook
    let safe: EdgeInsets
    @State private var editing = false
    @State private var pending: Confirmation?

    private struct Confirmation: Identifiable {
        let id = UUID()
        let originals: [Fields]
        let changes: Fields
        var deleting: Bool { changes["isDeleted"] == .bool(true) }
    }

    private func confirm(_ changes: Fields) {
        let originals = book.rows.filter { selection.ids.contains($0.recordID) }
        guard !changes.isEmpty, !originals.isEmpty else { return }
        pending = Confirmation(originals: originals, changes: changes)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 12) {
                Text("已选 \(selection.ids.count) 项").foregroundStyle(Color.secondaryInk)
                Spacer(minLength: 0)
                action("批量编辑", Color(0x3b82f6)) { withAnimation(.easeOut(duration: 0.3)) { editing = true } }
                action("批量删除", .negative) { confirm(["isDeleted": .bool(true)]) }
            }
            .font(.system(size: 14)).padding([.horizontal, .top], 16).padding(.bottom, safe.bottom)
            .background(Color.card.opacity(0.9)).background(.ultraThinMaterial)
            .overlay(alignment: .top) { Color.pair(0xe5e7eb, 0x27272a).frame(height: 1) }
            if editing {
                Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.4)).transition(.opacity)
                BatchEditor(
                    categories: book.categories, safe: safe, accent: Color(uiColor: model.tint),
                    close: { editing = false }, save: confirm
                )
                .transition(.move(edge: .bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .alert(item: $pending) { item in
            let verb = item.deleting ? "删除" : "更新"
            let confirm: () -> Void = {
                Task { @MainActor in
                    if await model.update(item.originals, changes: item.changes, batch: true) {
                        editing = false
                        selection = HomeSelection()
                    }
                }
            }
            return Alert(
                title: Text("确定要\(verb)选中的 \(item.originals.count) 条记录吗？"),
                primaryButton: item.deleting
                    ? .destructive(Text("确定"), action: confirm)
                    : .default(Text("确定"), action: confirm), secondaryButton: .cancel(Text("取消")))
        }
    }

    private func action(_ title: String, _ color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).fontWeight(.medium).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 36)
                .background(color, in: RoundedRectangle(cornerRadius: 8))
        }
        .disabled(selection.ids.isEmpty || model.saving).opacity(selection.ids.isEmpty ? 0.5 : 1)
    }
}

private struct BatchEditor: View {
    let categories: [Fields]
    let safe: EdgeInsets
    let accent: Color
    let close: () -> Void
    let save: (Fields) -> Void
    @State private var editCategory = false
    @State private var category: String?
    @State private var editDate = false
    @State private var date = Date.now
    @State private var editNote = false
    @State private var note = ""
    private var calendar: Calendar { Calendar(identifier: .gregorian) }

    private func submit() {
        var fields: Fields = [:]
        if editCategory, let category { fields["categoryId"] = .string(category) }
        if editDate { fields["date"] = .number(Decimal(date.ms)) }
        if editNote { fields["note"] = .string(note) }
        if !fields.isEmpty { save(fields) }
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 24) {
                HStack {
                    Button("取消", action: close).foregroundStyle(Color.secondaryInk)
                    Spacer()
                    Text("批量修改").font(.system(size: 18, weight: .bold))
                    Spacer()
                    Button("保存", action: submit).fontWeight(.bold).foregroundStyle(accent)
                }.font(.system(size: 16)).frame(height: 28)
                ViewThatFits(in: .vertical) {
                    options.fixedSize(horizontal: false, vertical: true)
                    ScrollView { options }.scrollIndicators(.hidden).frame(maxHeight: geometry.size.height * 0.7)
                }
                .frame(maxHeight: geometry.size.height * 0.7, alignment: .top)
            }
            .padding([.top, .horizontal], 24).padding(.bottom, safe.bottom + 16)
            .frame(maxWidth: 448)
            .background(Color.card, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var options: some View {
        VStack(spacing: 24) {
            VStack(spacing: 12) {
                checkbox("修改分类", $editCategory)
                if editCategory { categoryGrid }
            }
            VStack(spacing: 12) {
                checkbox("修改日期", $editDate)
                if editDate { dates }
            }.padding(.top, 17).overlay(alignment: .top) { Color.disc.frame(height: 1) }
            VStack(spacing: 12) {
                checkbox("修改备注", $editNote)
                if editNote {
                    TextField("输入新备注...", text: $note).font(.system(size: 14)).padding(12)
                        .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(.top, 17).overlay(alignment: .top) { Color.disc.frame(height: 1) }
        }
        .padding(.bottom, 24)
    }

    private func checkbox(_ label: String, _ enabled: Binding<Bool>) -> some View {
        Button {
            enabled.wrappedValue.toggle()
        } label: {
            HStack {
                Text(label).font(.system(size: 14, weight: .medium))
                Spacer()
                RoundedRectangle(cornerRadius: 4)
                    .fill(enabled.wrappedValue ? accent : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4).strokeBorder(
                            enabled.wrappedValue ? accent : Color.secondaryInk)
                    )
                    .frame(width: 20, height: 20)
                    .overlay { if enabled.wrappedValue { LedgerIcon("Check", 16).foregroundStyle(.white) } }
            }
            .contentShape(Rectangle())
        }
        .accessibilityValue(enabled.wrappedValue ? "已选" : "未选")
    }

    private var categoryGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
            ForEach(categories.prefix(15), id: \.recordID) { item in
                let chosen = item.recordID == category
                Button {
                    category = item.recordID
                } label: {
                    VStack(spacing: 4) {
                        LedgerIcon(item["icon"]?.string ?? "HelpCircle", 16)
                            .foregroundStyle(chosen ? Color.white : .ink)
                            .frame(width: 32, height: 32)
                            .background(chosen ? accent : .pair(0xe5e7eb, 0x52525b), in: Circle())
                        Text(item["name"]?.string ?? "").font(.system(size: 10)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(chosen ? Color.active : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(12).background(Color.pair(0xf9fafb, 0x27272a), in: RoundedRectangle(cornerRadius: 12))
    }

    private var dates: some View {
        HStack(spacing: 8) {
            ForEach(-1...1, id: \.self) { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: .now) ?? .now
                let chosen = calendar.isDate(day, inSameDayAs: date)
                Button {
                    date = day
                } label: {
                    Text(offset == 0 ? "今天" : (offset < 0 ? "昨天" : "明天"))
                        .foregroundStyle(chosen ? Color.white : .ink)
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .background(chosen ? accent : .active, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            Text(
                String(
                    format: "%04d/%02d/%02d", calendar.component(.year, from: date),
                    calendar.component(.month, from: date), calendar.component(.day, from: date))
            )
            .foregroundStyle(Color.secondaryInk).padding(.horizontal, 8)
        }
        .font(.system(size: 12)).padding(12)
        .background(Color.pair(0xf9fafb, 0x27272a), in: RoundedRectangle(cornerRadius: 12))
    }
}
