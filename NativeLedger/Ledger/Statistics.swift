import SwiftUI
import Charts

struct BudgetMeter:View {
    @EnvironmentObject var s:Store
    let config:Budget
    var masked = false
    var body:some View {
        let period = Period(rawValue:config.displayType) ?? .month
        let used = period.rows(s.data.items,s.anchor).totals
        let target = config.targets[period.rawValue] ?? Target()
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("本\(period.title)预算",systemImage:"target").font(.headline)
                Spacer()
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            if target.expense > 0 { meter("支出",used.expense,target.expense,false) }
            if target.income > 0 { meter("收入",used.income,target.income,true) }
        }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:.rect(cornerRadius:22))
    }
    func meter(_ title:String,_ spent:Decimal,_ limit:Decimal,_ income:Bool) -> some View {
        let fraction = (spent/limit).double
        let warn = !income && fraction * 100 >= Double(config.notifyThreshold)
        return VStack(spacing:6) {
            HStack {
                Text(title)
                if !masked { Text("\(s.data.display(spent)) / \(s.data.display(limit))").monospacedDigit() }
                Spacer()
                Text(fraction.formatted(.percent.precision(.fractionLength(0)))).bold().foregroundStyle(warn ? Color.orange : Color.secondary)
            }.font(.caption)
            ProgressView(value:min(1,max(0,fraction))).tint(warn ? .orange : income ? .incoming : .accentColor)
        }
    }
}
struct BudgetView:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    @State private var value = Budget()
    var body:some View {
        NavigationStack {
            Form {
                Toggle("启用预算",isOn:$value.enabled)
                Picker("首页周期",selection:$value.displayType) {
                    ForEach(Period.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Stepper("提醒阈值 \(value.notifyThreshold)%",value:$value.notifyThreshold,in:0...100,step:5)
                ForEach(Period.allCases) { period in
                    Section("每\(period.title)目标 · 人民币") {
                        target(period,"支出上限",\.expense)
                        target(period,"收入目标",\.income)
                    }
                }
            }.navigationTitle("预算管理").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("保存") {
                    if s.edit("更新预算",{ $0.settings.budget = value }) { dismiss() }
                } }
                .onAppear { value = s.settings.budget ?? Budget() }
        }
    }
    func target(_ p:Period,_ title:String,_ path:WritableKeyPath<Target,Decimal>) -> some View {
        LabeledContent(title) {
            TextField("0",value:Binding(get:{ value.targets[p.rawValue]?[keyPath:path] ?? 0 },set:{ value.targets[p.rawValue,default:Target()][keyPath:path] = max(0,$0) }),format:.number)
                .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
        }
    }
}
struct Segment:Identifiable {
    var id:String
    var name:String
    var rows:[Entry]
    var color:Color
    var amount:Decimal { rows.reduce(0) { $0+$1.amount } }
}
struct Statistics:View {
    @EnvironmentObject var s:Store
    @State private var income = false
    @State private var grouping = false
    @State private var chosen:Double?
    @State private var filter = ""
    var segments:[Segment] {
        let rows = s.rows.filter { $0.income == income }
        let groups = s.data.groups
        let bins = Dictionary(grouping:rows) { row -> String in
            grouping ? (groups.first { $0.categoryIds.contains(row.categoryId) }?.id ?? "_none") : row.categoryId
        }
        return bins.map { (id,rows) in
            let cat = s.data.categories.first { $0.id == id }
            let group = groups.first { $0.id == id }
            let color = cat?.hue ?? Color(hex:palette[abs((group?.order ?? 0) % palette.count)])
            return Segment(id:id,name:cat?.name ?? group?.name ?? "未分组",rows:rows,color:color)
        }.sorted { $0.amount > $1.amount }
    }
    var trend:[Date:Target] {
        let component:Calendar.Component = s.period == .year ? .month : .day
        return Dictionary(grouping:s.rows) { Period.calendar.dateInterval(of:component,for:$0.time)?.start ?? $0.time }.mapValues(\.totals)
    }
    var body:some View {
        NavigationStack {
            List {
                Section { RangeBar() }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if s.book.trading { trading }
                Section("收支趋势 · CNY") {
                    let points = trend
                    Chart(points.keys.sorted(),id:\.self) { date in
                        BarMark(x:.value("日期",date,unit:s.period == .year ? .month : .day),y:.value("金额",points[date]?.expense.double ?? 0))
                            .foregroundStyle(by:.value("类别","支出")).position(by:.value("类别","支出")).cornerRadius(4)
                        BarMark(x:.value("日期",date,unit:s.period == .year ? .month : .day),y:.value("金额",points[date]?.income.double ?? 0))
                            .foregroundStyle(by:.value("类别","收入")).position(by:.value("类别","收入")).cornerRadius(4)
                    }.chartForegroundStyleScale(["支出":Color.outgoing,"收入":Color.incoming]).frame(height:180).padding(.vertical,10)
                }
                Section {
                    Picker("方向",selection:$income) { Text(s.book.trading ? "买入" : "支出").tag(false); Text(s.book.trading ? "卖出" : "收入").tag(true) }.pickerStyle(.segmented)
                    Toggle("按分类组汇总",isOn:$grouping)
                    if segments.isEmpty { ContentUnavailableView("本期暂无记录",systemImage:"chart.pie") }
                    else { breakdown }
                }
            }.navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.principal) { BookMenu() } }
                .onChange(of:income) { _,_ in chosen = nil }
                .onChange(of:grouping) { _,_ in chosen = nil }
        }
    }
    @ViewBuilder var breakdown:some View {
        let bins = segments
        let total = bins.reduce(Decimal.zero) { $0+$1.amount }
        let selected = hit(bins)
        ZStack {
            Chart(bins) { bin in
                SectorMark(angle:.value("金额",bin.amount.double),innerRadius:.ratio(0.72),angularInset:1.4)
                    .cornerRadius(5).foregroundStyle(bin.color).opacity(selected == nil || selected?.id == bin.id ? 1 : 0.3)
            }.chartAngleSelection(value:$chosen)
            VStack {
                Text(selected?.name ?? "合计").foregroundStyle(.secondary).font(.caption)
                Text(s.data.display(selected?.amount ?? total)).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            }.frame(width:142).allowsHitTesting(false)
        }.frame(height:228).padding(.vertical,10)
        ForEach(bins) { bin in
            NavigationLink {
                DetailRows(rows:bin.rows).navigationTitle(bin.name)
            } label: {
                HStack {
                    Circle().fill(bin.color).frame(width:10,height:10)
                    Text(bin.name)
                    if total > 0 { Text((bin.amount/total).double.formatted(.percent.precision(.fractionLength(1)))).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Text(s.data.display(bin.amount)).monospacedDigit()
                }
            }
        }
    }
    func hit(_ bins:[Segment]) -> Segment? {
        guard let chosen else { return nil }
        var running = 0.0
        for bin in bins { running += bin.amount.double; if chosen <= running { return bin } }
        return nil
    }
    @ViewBuilder var trading:some View {
        let set = Set(s.rows.map(\.id))
        let stocks = s.data.labels.map { ($0,s.data.inventory($0.id)) }
        let profit = stocks.flatMap { $0.1.profits }.filter { set.contains($0.key) }.reduce(Decimal.zero) { $0+$1.value }
        Section("交易账本") {
            LabeledContent("本期已实现盈亏",value:s.data.display(profit)).bold()
            ForEach(stocks,id:\.0.id) { cat,stock in
                NavigationLink {
                    List {
                        ForEach(stock.available) { lot in
                            Section(lot.buy.time.formatted(date:.abbreviated,time:.shortened)) {
                                LabeledContent("剩余数量",value:lot.remaining.text)
                                LabeledContent("单位成本",value:s.data.display(lot.unitCost))
                                ForEach(lot.keys) { key in Text(key.value).textSelection(.enabled) }
                            }
                        }
                        if !stock.invalid.isEmpty { Text("有 \(stock.invalid.count) 条记录缺少有效批次，盈亏未计入这些记录。").foregroundStyle(.orange) }
                    }.navigationTitle(cat.name)
                } label: { LabeledContent(cat.name,value:"库存 " + stock.quantity.text) }
            }
        }
    }
}
struct DetailRows:View {
    @EnvironmentObject var s:Store
    var rows:[Entry]
    @State private var item:Entry?
    var body:some View {
        List(rows.sorted { $0.date > $1.date }) { row in
            Button { item = s.data.transactions.first { $0.id == row.id && $0.active } } label: {
                VStack(alignment:.leading) { Text(row.time,style:.date).font(.caption); EntryRow(row:row) }
            }.buttonStyle(.plain)
        }.sheet(item:$item) { EntryEditor(entry:$0).ledgerAlert(s) }
    }
}
