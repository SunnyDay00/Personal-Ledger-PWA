import SwiftUI

struct BooksView:View {
    @EnvironmentObject var s:Store
    @State private var edit:Book?
    @State private var create = false
    @State private var remove:Book?
    var body:some View {
        List {
            Section("点击切换，左滑编辑或删除") {
                ForEach(s.data.books) { book in
                    Button { s.select(book.id) } label: {
                        HStack {
                            Image(systemName:book.trading ? "shippingbox.fill" : "book.closed.fill").foregroundStyle(Color(hex:book.themeColor))
                            VStack(alignment:.leading) {
                                Text(book.name)
                                Text("\(book.trading ? "交易" : "日常") · \(book.currency)" + (s.settings.defaultLedgerId == book.id ? " · 默认" : "")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if book.id == s.book.id { Image(systemName:"checkmark") }
                        }
                    }.buttonStyle(.plain)
                    .swipeActions {
                        if s.data.books.count > 1 { Button("删除",role:.destructive) { remove = book } }
                        Button("编辑") { edit = book }.tint(.indigo)
                    }
                    .contextMenu {
                        Button("编辑") { edit = book }
                        Button("设为默认") { s.edit("设为默认账本") { $0.settings.defaultLedgerId = book.id } }
                    }
                }
            }
            Button("添加账本",systemImage:"plus") { create = true }
            Section("当前账本") {
                NavigationLink("分类与分组") { CategoriesView() }
                if !s.book.trading { NavigationLink("自动记账") { RulesView() } }
            }
        }.navigationTitle("账本管理")
            .sheet(item:$edit) { BookEditor(existing:$0).ledgerAlert(s) }
            .sheet(isPresented:$create) { BookEditor(existing:nil).ledgerAlert(s) }
            .confirmationDialog("删除账本及其记录？",isPresented:Binding(get:{remove != nil},set:{if !$0 { remove = nil }}),titleVisibility:.visible,presenting:remove) { book in
                Button("删除 \(book.name)",role:.destructive) {
                    s.edit("删除账本 \(book.name)") { data in
                        guard data.books.count > 1 else { throw LedgerError("至少保留一个账本") }
                        data.ledgers.modify([book.id]) { $0.isDeleted = true }
                        let ids = Set(data.transactions.filter { $0.ledgerId == book.id }.map(\.id))
                        let cats = Set(data.categories.filter { $0.ledgerId == book.id }.map(\.id))
                        let groups = Set(data.categoryGroups.filter { $0.ledgerId == book.id }.map(\.id))
                        data.transactions.modify(ids) { $0.isDeleted = true }
                        data.categories.modify(cats) { $0.isDeleted = true }
                        data.categoryGroups.modify(groups) { $0.isDeleted = true }
                        data.settings.autoRecords?.removeAll { $0.ledgerId == book.id }
                        data.settings.homeQuickActions?.removeAll { $0.ledgerId == book.id }
                        if data.settings.defaultLedgerId == book.id { data.settings.defaultLedgerId = data.books.first?.id }
                    }
                }
            }
    }
}
struct BookEditor:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    let existing:Book?
    @State private var name = ""
    @State private var trading = false
    @State private var currency = "CNY"
    @State private var color = palette[0]
    @State private var preferred = false
    var body:some View {
        NavigationStack {
            Form {
                TextField("账本名称",text:$name)
                Picker("账本类型",selection:$trading) { Text("日常收支").tag(false);Text("买卖交易").tag(true) }.disabled(existing != nil)
                Section {
                    Picker("显示币种",selection:$currency) { ForEach(currencies,id:\.self) { Text($0).tag($0) } }
                    Button("更新汇率") { s.perform {
                        let rates = try await Network.rates()
                        s.edit("",undo:false,sync:false) { $0.exchangeRates = rates }
                    } }
                } footer: { Text("记账基准为人民币。没有可用汇率时显示人民币。") }
                Toggle("设为默认账本",isOn:$preferred)
                Section("账本颜色") { Colors(selected:$color) }
            }
            .navigationTitle(existing == nil ? "新建账本" : "编辑账本")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("保存") { save() }.disabled(name.trimmed.isEmpty) }
            }
            .onAppear {
                name = existing?.name ?? (s.data.books.isEmpty ? "日常账本" : "")
                trading = existing?.trading ?? false
                currency = existing?.currency ?? "CNY"
                color = existing?.themeColor ?? palette[0]
                preferred = s.data.books.isEmpty || (existing != nil && s.settings.defaultLedgerId == existing?.id)
            }
        }
    }
    func save() {
        var book = existing ?? Book(name:name.trimmed)
        book.name = name.trimmed
        book.themeColor = color
        book.ledgerType = trading ? "trading" : "accounting"
        book.displayCurrency = currency
        do {
            try s.update("保存账本 \(book.name)") { next in
                if existing == nil { next.snapshot.create(book) } else { next.snapshot.ledgers.put(book) }
                if preferred { next.snapshot.settings.defaultLedgerId = book.id }
                else if next.snapshot.settings.defaultLedgerId == book.id { next.snapshot.settings.defaultLedgerId = nil }
                next.snapshot.settings.settingsUpdatedAt = nowMS()
                next.welcomed = true
            }
            s.queueSync()
            dismiss()
        } catch { s.error = error.localizedDescription }
    }
}
struct Colors:View {
    @Binding var selected:String
    var body:some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4)) {
            ForEach(palette,id:\.self) { hex in
                Button { selected = hex } label: {
                    Circle().fill(Color(hex:hex)).frame(width:42,height:42).overlay { if selected == hex { Image(systemName:"checkmark").foregroundStyle(.white) } }
                }.buttonStyle(.plain).accessibilityLabel("颜色 \(hex)")
            }
        }
    }
}
struct CategoriesView:View {
    @EnvironmentObject var s:Store
    @State private var type = "expense"
    @State private var adding = false
    @State private var edit:Category?
    @State private var grouping = false
    @State private var group:CategoryGroup?
    var kind:String { s.book.trading ? "trade" : type }
    var visible:[Category] { s.data.labels.filter { $0.type == kind } }
    var body:some View {
        List {
            Section("分组") {
                ForEach(s.data.groups) { item in
                    Button { group = item } label: { LabeledContent(item.name,value:"\(item.categoryIds.count) 个分类") }
                }.onMove { from,to in
                    var rows = s.data.groups
                    rows.move(fromOffsets:from,toOffset:to)
                    s.edit("分组排序") { value in
                        for (index,var row) in rows.enumerated() { row.order = index; value.categoryGroups.put(row) }
                    }
                }
                Button("新建分组",systemImage:"plus") { grouping = true }
            }
            Section {
                if !s.book.trading {
                    Picker("收支",selection:$type) { Text("支出").tag("expense");Text("收入").tag("income") }.pickerStyle(.segmented)
                }
                Button("新增分类",systemImage:"plus") { adding = true }
                ForEach(visible) { item in
                    Button { edit = item } label: { Label(item.name,systemImage:item.symbol).foregroundStyle(item.hue) }
                }.onMove { from,to in
                    var rows = visible
                    rows.move(fromOffsets:from,toOffset:to)
                    s.edit("分类排序") { value in
                        for (index,var row) in rows.enumerated() { row.order = index; value.categories.put(row) }
                    }
                }
            }
        }.navigationTitle("分类与分组").toolbar { EditButton() }
            .sheet(isPresented:$adding) { CategoryEditor(existing:nil,initial:kind).ledgerAlert(s) }
            .sheet(item:$edit) { CategoryEditor(existing:$0,initial:kind).ledgerAlert(s) }
            .sheet(isPresented:$grouping) { GroupEditor(item:CategoryGroup(ledgerId:s.book.id,name:"",order:s.data.groups.count)).ledgerAlert(s) }
            .sheet(item:$group) { GroupEditor(item:$0).ledgerAlert(s) }
    }
}
struct GroupEditor:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    @State var item:CategoryGroup
    @State private var show = true
    @State private var deleting = false
    var body:some View {
        NavigationStack {
            List {
                TextField("分组名称",text:$item.name)
                Toggle("录入时显示",isOn:$show)
                Section("每个分类只能属于一个分组") {
                    ForEach(s.data.labels) { cat in
                        Button {
                            if item.categoryIds.contains(cat.id) { item.categoryIds.removeAll { $0 == cat.id } }
                            else { item.categoryIds.append(cat.id) }
                        } label: {
                            HStack { Label(cat.name,systemImage:cat.symbol);Spacer();if item.categoryIds.contains(cat.id) { Image(systemName:"checkmark") } }
                        }
                    }
                }
                if s.data.groups.contains(where: { $0.id == item.id }) {
                    Button("删除分组",role:.destructive) { deleting = true }
                }
            }.navigationTitle("分类组")
                .toolbar { Button("保存") {
                    if s.edit("保存分类组",{ value in
                        value.saveGroup(item)
                        var visibility = value.settings.categoryGroupVisibility ?? [:]
                        visibility[item.id] = show
                        value.settings.categoryGroupVisibility = visibility
                    }) { dismiss() }
                }.disabled(item.name.trimmed.isEmpty) }
                .onAppear { show = s.settings.categoryGroupVisibility?[item.id] ?? true }
                .confirmationDialog("删除分组？",isPresented:$deleting) {
                    Button("删除分组",role:.destructive) {
                        if s.edit("删除分组",{ $0.categoryGroups.modify([item.id]) { $0.isDeleted = true } }) { dismiss() }
                    }
                }
        }
    }
}
struct CategoryEditor:View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    var existing:Category?
    var initial:String
    @State private var name = ""
    @State private var icon = "tag.fill"
    @State private var card = false
    @State private var buy = "0"
    @State private var sell = "0"
    @State private var buyCode = "CNY"
    @State private var sellCode = "CNY"
    @State private var destination = ""
    @State private var confirm = false
    @State private var symbolFilter = ""
    var count:Int { s.data.items.filter { $0.categoryId == existing?.id }.count }
    var body:some View {
        NavigationStack {
            Form {
                TextField("分类名称",text:$name)
                if initial == "trade" {
                    Toggle("卡密商品",isOn:$card).disabled(count > 0)
                    currency("买入",code:$buyCode,fee:$buy)
                    currency("卖出",code:$sellCode,fee:$sell)
                }
                Section("图标") {
                    TextField("搜索 SF Symbols（英文）",text:$symbolFilter).textInputAutocapitalization(.never)
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:6),spacing:12) {
                        ForEach((symbols + extraSymbols).filter { symbolFilter.isEmpty || $0.localizedCaseInsensitiveContains(symbolFilter) },id:\.self) { value in
                            Button { icon = value } label: {
                                Image(systemName:value).frame(width:40,height:40).background(Color.accentColor.opacity(icon == value ? 0.2 : 0),in:Circle())
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                if let existing {
                    Section("已关联 \(count) 笔") {
                        Picker("转移至",selection:$destination) {
                            Text("不转移").tag("")
                            ForEach(s.data.labels.filter { $0.id != existing.id && $0.type == initial && $0.card == existing.card }) { Text($0.name).tag($0.id) }
                        }
                        Button(destination.isEmpty ? "删除分类" : "转移并删除",role:.destructive) { confirm = true }.disabled(count > 0 && destination.isEmpty)
                    }
                }
            }.navigationTitle(existing == nil ? "新增分类" : "编辑分类")
                .onAppear {
                    guard let existing else { return }
                    name = existing.name
                    icon = existing.symbol
                    card = existing.card
                    buy = (existing.buyFeeRate ?? 0).text
                    sell = (existing.sellFeeRate ?? 0).text
                    buyCode = existing.buyCurrency ?? "CNY"
                    sellCode = existing.sellCurrency ?? "CNY"
                }
                .toolbar { Button("保存") { save() }.disabled(name.trimmed.isEmpty) }
                .confirmationDialog("确认移除分类？",isPresented:$confirm,titleVisibility:.visible) {
                    Button("确认",role:.destructive) {
                        guard let existing else { return }
                        if s.edit("删除或转移分类",{ value in
                            if let target = value.labels.first(where:{ $0.id == destination }) { try value.transfer(existing,to:target) }
                            else if count == 0 { value.removeCategory(existing.id) }
                        }) { dismiss() }
                    }
                }
        }
    }
    func currency(_ label:String,code:Binding<String>,fee:Binding<String>) -> some View {
        HStack {
            Text(label)
            Picker(label,selection:code) { ForEach(currencies,id:\.self) { Text($0).tag($0) } }.labelsHidden()
            Text("费率 %")
            TextField("0",text:fee).keyboardType(.decimalPad)
        }
    }
    func save() {
        var cat = existing ?? Category(ledgerId:s.book.id,name:name,type:initial,isCustom:true,order:s.data.labels.count)
        cat.name = name.trimmed
        if existing?.symbol != icon { cat.icon = icon }
        if initial == "trade" {
            guard let b = buy.number, let f = sell.number, b < 100, f < 100 else { s.error = "费率需在 0 至 100% 之间"; return }
            cat.buyCurrency = buyCode
            cat.sellCurrency = sellCode
            cat.buyFeeRate = b
            cat.sellFeeRate = f
            cat.tradeItemType = card ? "cardKey" : "normal"
        }
        if s.edit("保存分类",{ $0.categories.put(cat) }) { dismiss() }
    }
}
let extraSymbols = """
airpods airpodspro applewatch laptopcomputer iphone ipad macbook macpro.gen3 server.rack printer.fill keyboard display tv.fill headphones.circle speaker.wave.2.fill radio.fill camera.fill video.fill photo.fill paintbrush.fill paintpalette.fill pencil ruler.fill scissors paperclip paperplane.fill envelope.fill tray.fill doc.fill folder.fill newspaper.fill books.vertical.fill bookmark.fill calendar clock.fill alarm.fill timer hourglass flag.fill bell.fill star.fill bolt.circle.fill cloud.fill moon.fill sun.max.fill snowflake flame.fill drop.fill leaf.fill tree.fill carrot.fill fish.fill birthday.cake.fill takeoutbag.and.cup.and.straw.fill wineglass.fill mug.fill popcorn.fill oven.fill refrigerator.fill microwave.fill cooktop.fill washer.fill dryer.fill bed.double.fill sofa.fill chair.fill lamp.desk.fill lightbulb.fill fan.fill shower.fill bathtub.fill door.left.hand.closed building.2.fill building.columns.fill storefront.fill tent.fill beach.umbrella.fill mountain.2.fill globe map.fill location.fill mappin.circle.fill road.lanes car.side.fill taxi.fill ferry.fill bicycle scooter figure.walk figure.run figure.hiking figure.pool.swim helmet.fill dumbbell.fill basketball.fill baseball.fill football.fill tennisball.fill volleyball.fill trophy.fill medal.fill ticket.fill theatermasks.fill guitars music.mic puzzlepiece.fill dice.fill suit.spade.fill suit.heart.fill suit.diamond.fill suit.club.fill person.fill person.2.fill person.3.fill face.smiling.fill hands.sparkles.fill hand.thumbsup.fill balloons.fill crown.fill handbag.fill shoe.fill sunglasses.fill eye.fill mustache.fill bandage.fill syringe.fill stethoscope lungs.fill brain.head.profile ear.fill cat.fill dog.fill bird.fill ant.fill hare.fill tortoise.fill ladybug.fill wrench.fill hammer.fill screwdriver.fill gearshape.fill lock.fill shield.fill umbrella.fill suitcase.fill backpack.fill wallet.pass.fill percent yensign.circle.fill eurosign.circle.fill sterlingSign.circle.fill bitcoinSign.circle.fill chart.bar.fill chart.pie.fill arrow.up.right.circle.fill arrow.down.left.circle.fill arrow.triangle.2.circlepath.circle.fill qrcode barcode.viewfinder checkmark.seal.fill seal.fill square.stack.fill
""".lowercased().split(separator:" ").map(String.init).filter { UIImage(systemName:$0) != nil }
