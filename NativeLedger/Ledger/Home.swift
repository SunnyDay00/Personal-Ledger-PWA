import SwiftUI
import Charts

struct HomeView: View {
    @EnvironmentObject var s: Store
    @State private var selection = Set<String>()
    @State private var batch = false
    @State private var searching = false
    @State private var ascending = false
    @State private var amountSort = 0
    @State private var deleting = Set<String>()
    @State private var moving = false
    @State private var budget = false
    @AppStorage("masked") private var masked = false
    var body: some View {
        NavigationStack {
            let byDay = grouped
            let sortedDays = byDay.keys.sorted { ascending ? $0 < $1 : $0 > $1 }
            List {
                Section {
                    RangeBar()
                    Overview(masked:$masked)
                    if let config = s.settings.budget, config.enabled && !s.book.trading {
                        Button { budget = true } label: { BudgetMeter(config:config,masked:masked) }.buttonStyle(.plain)
                    }
                }.listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top:5,leading:0,bottom:5,trailing:0))
                if s.rows.isEmpty {
                    ContentUnavailableView("本\(s.period.title)还没有记录",systemImage:"tray",description:Text("轻点下方的「记一笔」录入收支。"))
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(sortedDays,id:\.self) { date in
                        let rows = byDay[date] ?? []
                        Section {
                            ForEach(rows.sorted(by:ordered)) { entry in
                                Button {
                                    if batch { toggle(entry.id) } else { s.compose = entry }
                                } label: {
                                    HStack {
                                        if batch { Image(systemName:selection.contains(entry.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint) }
                                        EntryRow(row:entry,masked:masked)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                .swipeActions {
                                    Button("删除",systemImage:"trash",role:.destructive) { deleting = [entry.id] }
                                    Button("编辑",systemImage:"pencil") { s.compose = entry }.tint(.indigo)
                                }
                                .contextMenu {
                                    Button("复制一笔",systemImage:"plus.square.on.square") {
                                        var duplicate = entry
                                        duplicate.id = uid()
                                        duplicate.date = nowMS()
                                        duplicate.createdAt = duplicate.date
                                        duplicate.attachments = []
                                        duplicate.tradeAllocations = nil
                                        duplicate.tradeKeys = nil
                                        duplicate.tradeKeyAllocations = nil
                                        s.compose = duplicate
                                    }
                                    Button("多选",systemImage:"checkmark.circle") { batch = true; selection = [entry.id] }
                                }
                            }
                        } header: {
                            HStack {
                                Text(date.formatted(.dateTime.month().day().weekday()))
                                Spacer()
                                if !masked { Text(s.data.display(rows.totals.income - rows.totals.expense)).monospacedDigit() }
                            }
                        }
                    }
                }
            }
            .listSectionSpacing(14)
            .contentMargins(.bottom,76,for:.scrollContent)
            .navigationBarTitleDisplayMode(.inline)
            .animation(s.settings.enableAnimations == false ? nil : .snappy, value:s.anchor)
            .animation(s.settings.enableAnimations == false ? nil : .snappy, value:s.period)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { BookMenu() }
                ToolbarItem(placement:.topBarTrailing) {
                    Button("搜索",systemImage:"magnifyingglass") { searching = true }
                }
                ToolbarItem(placement:.topBarTrailing) {
                    Menu {
                        Button(batch ? "完成" : "批量管理",systemImage:"checklist") { selection = []; batch.toggle() }
                        Button("撤销上一步",systemImage:"arrow.uturn.backward") { s.undo() }.disabled(s.undoData == nil)
                        Toggle("日期正序",isOn:$ascending)
                        Picker("日内金额排序",selection:$amountSort) {
                            Text("按时间").tag(0); Text("从大到小").tag(1); Text("从小到大").tag(2)
                        }
                        Button("预算目标",systemImage:"target") { budget = true }
                        if s.secrets.session != nil {
                            Button("拉取云端更新",systemImage:"arrow.down.circle") { s.perform { try await s.sync(upload:false) } }
                        }
                    } label: { Image(systemName:"ellipsis") }
                }
            }
            .safeAreaInset(edge:.bottom) { bar.padding(.bottom,8) }
            .onChange(of:s.data.currentLedgerId) { _,_ in batch = false; selection = [] }
            .onChange(of:s.anchor) { _,_ in selection = [] }
            .onChange(of:s.period) { _,_ in selection = [] }
            .sheet(isPresented:$searching) { SearchView().ledgerAlert(s) }
            .sheet(isPresented:$budget) { BudgetView().ledgerAlert(s) }
            .sheet(isPresented:$moving) { BatchEditor(ids:selection) { selection = []; batch = false }.ledgerAlert(s) }
            .confirmationDialog("确认删除 \(deleting.count) 条记录？",isPresented:Binding(get:{!deleting.isEmpty},set:{if !$0 { deleting = [] }}),titleVisibility:.visible,presenting:deleting) { ids in
                Button("删除",role:.destructive) {
                    if s.edit("删除 \(ids.count) 条记录",{ $0.transactions.modify(ids) { $0.isDeleted = true } }) { selection = []; batch = false }
                }
            }
        }
    }
    var grouped: [Date:[Entry]] { Dictionary(grouping:s.rows) { Period.calendar.startOfDay(for:$0.time) } }
    func ordered(_ a:Entry,_ b:Entry) -> Bool {
        if amountSort != 0 && a.amount != b.amount { return amountSort == 1 ? a.amount > b.amount : a.amount < b.amount }
        return ascending ? a.date < b.date : a.date > b.date
    }
    func toggle(_ id:String) { if !selection.insert(id).inserted { selection.remove(id) } }
    @ViewBuilder var bar: some View {
        if batch {
            HStack(spacing:18) {
                Button("全选") { selection = Set(s.rows.map(\.id)) }
                if !s.book.trading { Button("修改") { moving = true }.disabled(selection.isEmpty) }
                Button("删除 \(selection.count)",role:.destructive) { deleting = selection }.disabled(selection.isEmpty)
                Button("完成") { batch = false; selection = [] }
            }.padding().glassEffect(.regular)
        } else {
            Button { s.newEntry() } label: {
                Label("记一笔",systemImage:"plus").font(.headline).padding(.horizontal,18).padding(.vertical,5)
            }.buttonStyle(.glassProminent).controlSize(.large)
        }
    }
}
struct EntryRow: View {
    @EnvironmentObject var s:Store
    let row:Entry
    var masked = false
    var body: some View {
        let cat = s.data.categories.first { $0.id == row.categoryId }
        let color = cat?.hue ?? .secondary
        HStack(spacing:12) {
            Image(systemName:cat?.symbol ?? "tag.fill").foregroundStyle(color).frame(width:40,height:40).background(color.opacity(0.12),in:Circle())
            VStack(alignment:.leading,spacing:4) {
                Text(cat?.name ?? "未分类").font(.body.weight(.medium))
                HStack(spacing:5) {
                    Text(row.time,style:.time)
                    if !row.attachments.isEmpty { Image(systemName:"paperclip") }
                    if !row.note.isEmpty { Text(row.note).lineLimit(1) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:4)
            VStack(alignment:.trailing,spacing:4) {
                Text(masked ? "••••" : (row.income ? "+" : "−") + s.data.display(row.amount))
                    .foregroundStyle(row.income ? Color.incoming : Color.primary).font(.body.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                if let qty = row.tradeQuantity { Text((row.income ? "卖出 " : "买入 ") + qty.text).font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(.vertical,3).accessibilityElement(children:.combine)
    }
}
struct Overview: View {
    @EnvironmentObject var s:Store
    @Binding var masked:Bool
    var body: some View {
        let totals = s.rows.totals
        let tint = Color(hex:s.book.themeColor)
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(s.book.trading ? "本期净流入" : "本期结余").font(.subheadline.weight(.medium))
                Spacer()
                Button(masked ? "显示金额" : "隐藏金额",systemImage:masked ? "eye.slash" : "eye") { masked.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.glass)
            }
            Text(masked ? "••••••" : s.data.display(totals.income - totals.expense))
                .font(.system(.largeTitle,design:.rounded,weight:.bold)).monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                .contentTransition(.numericText())
            HStack(spacing:16) {
                metric(s.book.trading ? "卖出" : "收入",totals.income,true)
                metric(s.book.trading ? "买入" : "支出",totals.expense,false)
            }.padding(.top,10)
        }
        .padding(22)
        .foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors:[tint,tint.mix(with:.black,by:0.40)],startPoint:.topLeading,endPoint:.bottomTrailing)
                RadialGradient(colors:[.cyan.opacity(0.38),.clear],center:.trailing,startRadius:1,endRadius:240)
                ForEach(0..<5,id:\.self) { i in
                    Circle().stroke(.white.opacity(0.10),lineWidth:1.2).frame(width:CGFloat(168+i*35)).offset(x:142,y:-58)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .clipShape(.rect(cornerRadius:30,style:.continuous))
        .shadow(color:tint.opacity(0.15),radius:10,y:6)
    }
    func metric(_ name:String,_ amount:Decimal,_ incoming:Bool) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Label(name,systemImage:incoming ? "arrow.down.left" : "arrow.up.right").font(.caption).opacity(0.88)
            Text(masked ? "••••" : s.data.display(amount)).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
struct SearchView: View {
    @EnvironmentObject var s: Store
    @Environment(\.dismiss) var dismiss
    @State private var query = ""
    @State private var type = ""
    @State private var minAmount = ""
    @State private var maxAmount = ""
    @State private var dates = false
    @State private var from = Period.month.bounds(Date()).start
    @State private var to = Date()
    @State private var all = false
    @State private var editing: Entry?
    var results:[Entry] {
        let names = Dictionary(uniqueKeysWithValues:s.data.categories.map { ($0.id,$0.name) })
        let end = Period.calendar.startOfDay(for:to).addingTimeInterval(1)
        let next = Period.calendar.date(byAdding:.day,value:1,to:Period.calendar.startOfDay(for:to)) ?? end
        let lower = minAmount.number ?? 0, upper = maxAmount.number ?? Decimal.greatestFiniteMagnitude
        let liveBooks = Set(s.data.books.map(\.id))
        return (all ? s.data.transactions.live : s.data.items).filter { item in
            let text = "\(names[item.categoryId] ?? "") \(item.note) \(item.amount.text)"
            return liveBooks.contains(item.ledgerId) && (type.isEmpty || item.type == type) && (query.trimmed.isEmpty || text.localizedCaseInsensitiveContains(query.trimmed))
                && item.amount >= lower && item.amount <= upper && (!dates || (item.time >= Period.calendar.startOfDay(for:from) && item.time < next))
        }.sorted { $0.date > $1.date }
    }
    var body: some View {
        NavigationStack {
            List {
                DisclosureGroup("筛选条件") {
                    Toggle("跨账本搜索",isOn:$all)
                    Picker("类型",selection:$type) { Text("全部").tag(""); Text("支出").tag("expense"); Text("收入").tag("income") }
                    HStack { TextField("最低金额",text:$minAmount); TextField("最高金额",text:$maxAmount) }.keyboardType(.decimalPad)
                    Toggle("限制日期",isOn:$dates)
                    if dates { DatePicker("开始",selection:$from,displayedComponents:.date); DatePicker("结束",selection:$to,displayedComponents:.date) }
                }
                if query.isEmpty, let history = s.settings.searchHistory, !history.isEmpty {
                    Section("最近搜索") {
                        ForEach(history,id:\.self) { term in Button(term) { query = term } }
                        Button("清除历史") { s.remember("") }
                    }
                }
                let matches = results
                Section("\(matches.count) 条 · 净额 \(s.data.display(matches.totals.income - matches.totals.expense))") {
                    ForEach(matches) { row in
                        Button {
                            if !query.trimmed.isEmpty { s.remember(query.trimmed) }
                            s.select(row.ledgerId)
                            editing = row
                        } label: {
                            VStack(alignment:.leading) {
                                Text((s.data.ledgers.first { $0.id == row.ledgerId }?.name ?? "") + " · " + row.time.formatted(.dateTime.year().month().day())).font(.caption).foregroundStyle(.secondary)
                                EntryRow(row:row)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
            .searchable(text:$query,prompt:"分类、备注或金额")
            .onSubmit(of:.search) { if !query.trimmed.isEmpty { s.remember(query.trimmed) } }
            .navigationTitle("搜索").toolbar { Button("完成") { dismiss() } }
            .sheet(item:$editing) { EntryEditor(entry:$0).ledgerAlert(s) }
        }
    }
}
struct BatchEditor: View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    let ids:Set<String>
    let done:()->Void
    @State private var category = ""
    @State private var note = ""
    @State private var changeDate = false
    @State private var date = Date()
    var body: some View {
        let types = Set(s.data.items.filter { ids.contains($0.id) }.map(\.type))
        NavigationStack {
            Form {
                Picker("分类",selection:$category) {
                    Text("不修改").tag("")
                    ForEach(s.data.labels.filter { types.count == 1 && types.contains($0.type) }) { Text($0.name).tag($0.id) }
                }
                TextField("新备注（留空不改）",text:$note)
                Toggle("修改时间",isOn:$changeDate)
                if changeDate { DatePicker("时间",selection:$date) }
            }.navigationTitle("修改 \(ids.count) 条")
                .toolbar {
                    Button("保存") {
                        if s.edit("批量修改",{ value in
                            value.transactions.modify(ids) { row in
                                if !category.isEmpty { row.categoryId = category }
                                if !note.isEmpty { row.note = note }
                                if changeDate { row.date = date.ms }
                            }
                        }) { done(); dismiss() }
                    }
                }
        }
    }
}
