import LedgerCore
import SwiftUI
import UIKit

struct SearchText: Equatable {
    var value = ""
    var composing = false
}

/// markedTextRange is essential for Pinyin and other multi-step keyboards.
/// Never set UITextField.text over an active system composition.
struct SearchField: UIViewRepresentable {
    @Binding var text: SearchText
    let covered: Bool
    let submit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.placeholder = "搜索金额、分类、备注"
        field.font = .systemFont(ofSize: 14)
        field.returnKeyType = .search
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        let delegate = context.coordinator
        delegate.updating = true
        defer { delegate.updating = false }
        if !text.composing && field.markedTextRange != nil && text.value.isEmpty { field.unmarkText() }
        if field.markedTextRange == nil && field.text != text.value { field.text = text.value }
        if covered && field.isFirstResponder {
            Task { @MainActor [weak field] in field?.resignFirstResponder() }
        }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SearchField
        var updating = false
        init(_ parent: SearchField) { self.parent = parent }
        @objc func changed(_ field: UITextField) {
            guard !updating else { return }
            let next = SearchText(value: field.text ?? "", composing: field.markedTextRange != nil)
            if next != parent.text { parent.text = next }
        }
        func textFieldDidChangeSelection(_ textField: UITextField) {
            if parent.text.composing && textField.markedTextRange == nil { changed(textField) }
        }
        func textFieldDidEndEditing(_ textField: UITextField) { changed(textField) }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard textField.markedTextRange == nil else { return false }
            changed(textField)
            parent.submit(textField.text ?? "")
            textField.resignFirstResponder()
            return true
        }
    }
}

struct ChipRows: Layout {
    private func layout(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (CGSize, [CGPoint]) {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        var used: CGFloat = 0
        var origins: [CGPoint] = []
        for view in subviews {
            let fit = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            if x > 0 && x + fit.width > width {
                y += line + 8
                x = 0
                line = 0
            }
            origins.append(CGPoint(x: x, y: y))
            used = max(used, x + fit.width)
            x += fit.width + 8
            line = max(line, fit.height)
        }
        return (CGSize(width: width.isFinite ? width : used, height: y + line), origins)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal, subviews).0
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let fit = ProposedViewSize(width: bounds.width, height: nil)
        for (view, point) in zip(subviews, layout(fit, subviews).1) {
            view.place(
                at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                anchor: .topLeading, proposal: fit)
        }
    }
}

struct SearchDateControl: View {
    let label: String
    @Binding var day: SearchDay?
    var stacked = false
    @State private var showing = false
    @State private var chosen = Date.now

    private var title: String { stacked ? label : label + "日期" }

    var body: some View {
        let layout =
            stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Text(label).font(.system(size: 12, weight: stacked ? .medium : .regular)).foregroundStyle(
                Color.secondaryInk
            )
            .frame(width: stacked ? nil : 48, alignment: .leading).padding(.leading, stacked ? 4 : 0)
            Button {
                chosen = day?.date() ?? .now
                showing = true
            } label: {
                Text(day?.text ?? "").font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).frame(height: stacked ? 44 : 36)
                    .background(Color.disc, in: RoundedRectangle(cornerRadius: stacked ? 12 : 8))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(title)
        }
        .sheet(isPresented: $showing) {
            VStack {
                HStack {
                    Button("清除") {
                        day = nil
                        showing = false
                    }
                    Spacer()
                    Text(title).fontWeight(.medium)
                    Spacer()
                    Button("完成") {
                        day = SearchDay(chosen)
                        showing = false
                    }.fontWeight(.bold)
                }
                DatePicker(label, selection: $chosen, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                    .environment(\.calendar, Calendar(identifier: .gregorian))
            }
            .padding(16)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .presentationDetents([.medium, .large])
        }
    }
}

struct SearchFilterPanel: View {
    @Binding var filters: SearchFilters
    let catalog: SearchCatalog
    let book: HomeBook
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            group("日期范围") {
                VStack(spacing: 8) {
                    SearchDateControl(label: "开始", day: $filters.start)
                    SearchDateControl(label: "结束", day: $filters.end)
                }
            }
            group("金额筛选") {
                HStack(spacing: 8) {
                    choice("不限", filters.comparison == .none, padding: 12) { filters.comparison = .none }
                    choice("大于", filters.comparison == .gt, padding: 12) { filters.comparison = .gt }
                    choice("小于", filters.comparison == .lt, padding: 12) { filters.comparison = .lt }
                    if filters.comparison != .none {
                        TextField("输入金额", text: $filters.amount).keyboardType(.decimalPad)
                            .font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                            .background(Color.disc, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            group("账本范围") {
                HStack(spacing: 8) {
                    choice("当前账本", !filters.allBooks) { filters.scope(false) }
                    choice("全部账本", filters.allBooks) { filters.scope(true) }
                }
            }
            group("类型") {
                HStack(spacing: 8) {
                    choice("全部", filters.type == nil) { filters.type = nil }
                    choice(book.expenseLabel, filters.type == .expense) { filters.type = .expense }
                    choice(book.incomeLabel, filters.type == .income) { filters.type = .income }
                }
            }
            group("图片") {
                HStack(spacing: 8) {
                    choice("全部", filters.image == .all) { filters.image = .all }
                    choice("有图", filters.image == .hasImage) { filters.image = .hasImage }
                    choice("无图", filters.image == .noImage) { filters.image = .noImage }
                }
            }
            if !filters.allBooks { categories }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var categories: some View {
        group("分类") {
            ChipRows {
                choice("全部", filters.category == nil, round: true) { filters.category = nil }
                ForEach(catalog.categories, id: \.recordID) { row in
                    choice(
                        row["name"]?.string ?? "", filters.category == row.recordID, round: true,
                        icon: row["icon"]?.string ?? "Circle"
                    ) { filters.category = row.recordID }
                }
            }
        }
        if !catalog.groups.isEmpty {
            group("分类组") {
                ChipRows {
                    choice("全部", filters.group == nil, round: true) { filters.group = nil }
                    ForEach(catalog.groups) { item in
                        choice(item.name, filters.group == item.id, round: true) { filters.group = item.id }
                    }
                }
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(height: 16)
            content()
        }
    }

    private func choice(
        _ name: String, _ enabled: Bool, padding: CGFloat = 16, round: Bool = false,
        icon: String? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { LedgerIcon(icon, 12) }
                Text(name).lineLimit(1)
            }
            .font(.system(size: round ? 12 : 14, weight: .medium))
            .foregroundStyle(enabled ? Color.white : .ink)
            .padding(.horizontal, round ? 12 : padding).frame(height: round ? 28 : 36)
            .background(enabled ? accent : Color.disc, in: RoundedRectangle(cornerRadius: round ? 14 : 8))
        }
        .accessibilityAddTraits(enabled ? .isSelected : [])
    }
}
