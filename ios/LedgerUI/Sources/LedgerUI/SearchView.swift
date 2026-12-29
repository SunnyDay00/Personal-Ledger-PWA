import LedgerCore
import SwiftUI

struct SearchView: View {
    let model: LedgerHomeModel
    let book: HomeBook
    let input: HomeInput
    @State private var query = SearchText()
    @State private var filters = SearchFilters()
    @State private var expanded = false
    @State private var catalog: SearchCatalog
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { Color(uiColor: model.tint) }

    init(model: LedgerHomeModel, book: HomeBook, input: HomeInput) {
        self.model = model
        self.book = book
        self.input = input
        _catalog = State(initialValue: SearchCatalog(input, ledgerID: book.id))
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    inputRow
                    chips.padding(.bottom, 8)
                    if expanded {
                        ScrollView {
                            SearchFilterPanel(filters: $filters, catalog: catalog, book: book, accent: accent)
                        }
                        .scrollIndicators(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .frame(maxHeight: max(80, geometry.size.height - 206))
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
                .background(Color.card.opacity(0.8)).background(.ultraThinMaterial)
                .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
                ScrollView {
                    if !query.value.isEmpty || filters.active {
                        results.padding(16)
                    } else if !model.history.isEmpty {
                        pastSearches.padding(16)
                    }
                }
                .scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .background(Color.page.ignoresSafeArea())
        .onChange(of: input.generation) { _, _ in catalog = SearchCatalog(input, ledgerID: book.id) }
        .onChange(of: book.id) { _, id in
            catalog = SearchCatalog(input, ledgerID: id)
            filters.category = nil
            filters.group = nil
        }
        .task(id: query) {
            let snapshot = query
            guard !snapshot.composing, !snapshot.value.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard query == snapshot else { return }
            remember()
        }
        .onDisappear { remember() }
    }

    private func remember() {
        if !query.composing { model.rememberSearch(query.value) }
    }

    private var inputRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                LedgerIcon("Search", 16).foregroundStyle(Color.secondaryInk)
                SearchField(
                    text: $query, covered: model.routes.searchCovered,
                    submit: { model.rememberSearch($0) })
                if !query.value.isEmpty {
                    Button {
                        remember()
                        query = SearchText()
                    } label: {
                        LedgerIcon("XCircle", 16).foregroundStyle(Color.secondaryInk)
                    }
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(height: 36)
            .background(Color.disc, in: RoundedRectangle(cornerRadius: 8))
            Button("取消") {
                remember()
                model.overlay = nil
            }
            .font(.system(size: 14, weight: .medium)).foregroundStyle(accent).fixedSize()
        }
        .frame(height: 56)
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        LedgerIcon("Filter", 12)
                        Text("筛选")
                        if filters.active {
                            Text("\(filters.badge)").padding(.horizontal, 6).frame(height: 16)
                                .background(.white.opacity(0.2), in: Capsule()).padding(.leading, 4)
                        }
                    }
                    .fontWeight(.medium).foregroundStyle(filters.active ? Color.white : .ink)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(filters.active ? accent : Color.disc, in: Capsule())
                }
                if filters.active {
                    if let dates = filters.dateLabel { chip(dates, 0xdbeafe, 0x1e3a8a, 0x2563eb, 0x60a5fa) }
                    if let type = filters.type {
                        chip(
                            type == .income ? book.incomeLabel : book.expenseLabel,
                            0xf3e8ff, 0x581c87, 0x9333ea, 0xc084fc)
                    }
                    if let id = filters.category {
                        chip(
                            catalog.categoryByID[id]?["name"]?.string ?? "分类",
                            0xdcfce7, 0x14532d, 0x16a34a, 0x4ade80)
                    }
                    if let id = filters.group {
                        chip(
                            catalog.groups.first(where: { $0.id == id })?.name ?? "分类组",
                            0xffedd5, 0x7c2d12, 0xea580c, 0xfb923c)
                    }
                    if filters.hasAmount {
                        chip(
                            (filters.comparison == .gt ? "> " : "< ") + filters.amount + "元",
                            0xfce7f3, 0x831843, 0xdb2777, 0xf472b6)
                    }
                    if filters.image != .all {
                        chip(filters.image == .hasImage ? "有图" : "无图", 0xccfbf1, 0x134e4a, 0x0d9488, 0x2dd4bf)
                    }
                    Button("清除") { filters = SearchFilters() }
                        .padding(.horizontal, 8).foregroundStyle(Color.secondaryInk)
                }
            }
            .font(.system(size: 12))
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ text: String, _ day: Int, _ night: Int, _ ink: Int, _ darkInk: Int) -> some View {
        Text(text).padding(.horizontal, 10).frame(height: 24)
            .foregroundStyle(Color.pair(ink, darkInk))
            .background(Color.pair(day, night).opacity(scheme == .dark ? 0.3 : 1), in: Capsule())
    }

    private var pastSearches: some View {
        VStack(spacing: 8) {
            HStack {
                Text("搜索历史").fontWeight(.semibold).foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("清空") { model.rememberSearch(nil) }.foregroundStyle(accent)
            }
            .frame(height: 16)
            ChipRows {
                ForEach(model.history, id: \.self) { term in
                    Button {
                        query = SearchText(value: term)
                        model.rememberSearch(term)
                    } label: {
                        Text(term).padding(.horizontal, 12).frame(minHeight: 28)
                            .background(Color.panel, in: Capsule()).smallShadow()
                    }
                }
            }
        }
        .font(.system(size: 12))
    }

    private var results: some View {
        let rows = catalog.matches(query.value, filters)
        return LazyVStack(alignment: .leading, spacing: 12) {
            Text((query.value.isEmpty ? "筛选结果" : "搜索结果") + " (\(rows.count))")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk)
                .frame(height: 16)
            ForEach(rows, id: \.recordID) { row in
                SearchResultRow(model: model, catalog: catalog, row: row)
            }
            if rows.isEmpty {
                Text("未找到相关记录").font(.system(size: 16)).foregroundStyle(Color.secondaryInk)
                    .padding(.vertical, 40).frame(maxWidth: .infinity)
            }
        }
    }
}

private struct SearchResultRow: View {
    let model: LedgerHomeModel
    let catalog: SearchCatalog
    let row: Fields

    private var category: Fields { catalog.categoryByID[row["categoryId"]?.string ?? ""] ?? [:] }
    private var ledger: Fields { catalog.books[row["ledgerId"]?.string ?? ""] ?? [:] }
    private var income: Bool { row["type"] == .string("income") }
    private var keys: [String] { row["attachments"]?.array?.compactMap(\.string) ?? [] }
    private var accent: Color { Color(uiColor: model.tint) }

    private var annotation: String {
        let date = SearchDay(Date(ms: row["date"]?.millis ?? 0)).text
        let trading = ledger["ledgerType"] == .string("trading")
        var label = trading ? (income ? "卖出" : "买入") : (income ? "收入" : "支出")
        if let units = row["tradeQuantity"]?.number, units != 0 {
            label += " \(NSDecimalNumber(decimal: units).stringValue) 个"
        }
        let note = row["note"]?.string ?? ""
        return [date, label, note.isEmpty ? "无备注" : note, ledger["name"]?.string ?? ""].joined(separator: " · ")
    }

    var body: some View {
        let money = LedgerMoney(book: ledger, rates: catalog.rates)
        let title = category["name"]?.string ?? ""
        let value = (income ? "+" : "-") + money(row["amount"]?.number ?? 0)
        HStack(spacing: 12) {
            LedgerIcon(category["icon"]?.string ?? "Circle", 16).foregroundStyle(accent)
                .frame(width: 32, height: 32).background(Color.pair(0xf3f4f6, 0x3f3f46), in: Circle())
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .medium)).allowsHitTesting(false)
                    if !keys.isEmpty {
                        Button {
                            model.overlay = .images(keys)
                        } label: {
                            LedgerIcon("Image", 12).foregroundStyle(accent).padding(4).contentShape(Rectangle())
                        }
                        .accessibilityLabel("预览图片").padding(-4)
                    }
                }
                .frame(minHeight: 20)
                Text(annotation).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 16)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(.system(size: 16, weight: .medium)).monospacedDigit()
                .foregroundStyle(income ? Color.positive : .ink).fixedSize().allowsHitTesting(false)
        }
        .padding(12)
        .background {
            Button {
                model.overlay = .edit(row)
            } label: {
                RoundedRectangle(cornerRadius: 12).fill(Color.panel).contentShape(Rectangle())
            }
            .accessibilityLabel("\(title) \(value) \(annotation)")
        }
        .smallShadow()
    }
}
