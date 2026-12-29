import SwiftUI

struct RulesView:View {
    @EnvironmentObject var s:Store
    @State private var selected:Rule?
    var body:some View {
        List {
            Section {
                ForEach((s.settings.autoRecords ?? []).filter { $0.ledgerId == s.book.id }) { rule in
                    Button { selected = rule } label: {
                        HStack {
                            VStack(alignment:.leading) {
                                Text(rule.name)
                                Text((rule.enabled ? "已启用 · " : "已暂停 · ") + (rule.schedule.kind == "monthly" ? "每月" : rule.schedule.kind == "weekly" ? "每周" : "每天") + " " + rule.schedule.time).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(s.data.display(rule.amount))
                        }
                    }
                }
                Button("新增自动记账",systemImage:"plus") {
                    selected = Rule(name:"",ledgerId:s.book.id,type:"expense",categoryId:s.data.labels.first { $0.type == "expense" }?.id ?? "", amount:0)
                }
            } footer: { Text("App 在前台时执行，重新打开时补记错过的日期。月末不足指定天数时，在最后一天记账。") }
        }.navigationTitle("自动记账").sheet(item:$selected) { RuleEditor(rule:$0).ledgerAlert(s) }
    }
}
struct RuleEditor:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    @State var rule:Rule
    @State private var amount = ""
    @State private var time = Date()
    @State private var weekdays = Set<Int>()
    @State private var deleting = false
    var exists:Bool { s.settings.autoRecords?.contains(where: { $0.id == rule.id }) == true }
    var body:some View {
        NavigationStack {
            Form {
                Toggle("启用",isOn:$rule.enabled)
                TextField("名称 / 备注",text:$rule.name)
                TextField("金额（人民币）",text:$amount).keyboardType(.decimalPad)
                Picker("类型",selection:$rule.type) { Text("支出").tag("expense");Text("收入").tag("income") }
                    .onChange(of:rule.type) { _,value in rule.categoryId = s.data.labels.first { $0.type == value }?.id ?? "" }
                Picker("分类",selection:$rule.categoryId) {
                    ForEach(s.data.labels.filter { $0.type == rule.type }) { Text($0.name).tag($0.id) }
                }
                Picker("频率",selection:$rule.schedule.kind) {
                    Text("每天").tag("daily"); Text("每周").tag("weekly"); Text("每月").tag("monthly")
                }
                if rule.schedule.kind == "monthly" {
                    Stepper("每月 \(rule.schedule.dayOfMonth ?? 1) 日",value:Binding(get:{rule.schedule.dayOfMonth ?? 1},set:{rule.schedule.dayOfMonth = $0}),in:1...31)
                } else if rule.schedule.kind == "weekly" {
                    ForEach(0..<7,id:\.self) { n in
                        Button {
                            if !weekdays.insert(n).inserted { weekdays.remove(n) }
                        } label: { Label(["周日","周一","周二","周三","周四","周五","周六"][n],systemImage:weekdays.contains(n) ? "checkmark.circle.fill" : "circle") }
                    }
                }
                DatePicker("时间",selection:$time,displayedComponents:.hourAndMinute)
                if exists { Button("删除规则",role:.destructive) { deleting = true } }
            }.navigationTitle("自动记账")
                .toolbar { Button("保存") { save() } }
                .onAppear {
                    amount = rule.amount > 0 ? rule.amount.text : ""
                    let parts = rule.schedule.time.split(separator:":").compactMap { Int($0) }
                    if parts.count == 2 { time = Period.calendar.date(bySettingHour:parts[0],minute:parts[1],second:0,of:Date()) ?? Date() }
                    weekdays = Set(rule.schedule.weekdays ?? [1])
                }
                .confirmationDialog("删除自动记账规则？",isPresented:$deleting) {
                    Button("删除",role:.destructive) {
                        if s.edit("删除规则",{ $0.settings.autoRecords?.removeAll { $0.id == rule.id } }) { dismiss() }
                    }
                }
        }
    }
    func save() {
        guard let n = amount.number, n.rounded() > 0, !rule.name.trimmed.isEmpty,
              s.data.labels.contains(where: { $0.id == rule.categoryId && $0.type == rule.type }),
              rule.schedule.kind != "weekly" || !weekdays.isEmpty else { s.error = "请检查名称、金额、分类和重复日期"; return }
        rule.amount = n.rounded()
        rule.schedule.weekdays = weekdays.sorted()
        rule.schedule.time = String(format:"%02d:%02d",Period.calendar.component(.hour,from:time),Period.calendar.component(.minute,from:time))
        rule.updatedAt = nowMS()
        if exists { rule.lastRunAt = nowMS() }
        if s.edit("保存自动记账",{ value in
            var rules = value.settings.autoRecords ?? []
            rules.removeAll { $0.id == rule.id }
            rules.append(rule)
            value.settings.autoRecords = rules
        }) { dismiss() }
    }
}
struct ShortcutsView:View {
    @EnvironmentObject var s:Store
    @State private var name = ""
    @State private var income = false
    var actions:[Shortcut] { (s.settings.homeQuickActions ?? []).sorted { $0.order < $1.order } }
    var body:some View {
        Form {
            Section("长按 App 图标 · 最多 4 个") {
                ForEach(actions) { action in
                    LabeledContent(action.title,value:s.data.ledgers.first { $0.id == action.ledgerId }?.name ?? "已删除")
                }.onDelete { index in var list = actions; list.remove(atOffsets:index); save(list) }
                    .onMove { from,to in var list = actions; list.move(fromOffsets:from,toOffset:to); save(list) }
            }
            if actions.count < 4 {
                Section(s.book.name) {
                    TextField("快捷操作名称",text:$name)
                    Picker("类型",selection:$income) { Text("支出 / 买入").tag(false); Text("收入 / 卖出").tag(true) }
                    Button("添加快捷操作") {
                        save(actions + [Shortcut(title:name.trimmed,ledgerId:s.book.id,type:income ? "income" : "expense",order:actions.count)])
                        name = ""
                    }.disabled(name.trimmed.isEmpty)
                }
            }
        }.navigationTitle("主屏幕快捷操作").toolbar { EditButton() }
    }
    func save(_ list:[Shortcut]) {
        s.edit("更新快捷操作") { value in
            value.settings.homeQuickActions = list.enumerated().map { i,action in
                var item = action; item.order = i; return item
            }
        }
    }
}
