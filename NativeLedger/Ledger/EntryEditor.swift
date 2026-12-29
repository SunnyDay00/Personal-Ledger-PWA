import SwiftUI
import PhotosUI

struct EntryEditor: View {
    @EnvironmentObject var s:Store
    @Environment(\.dismiss) var dismiss
    @State var entry: Entry
    @State private var amount = ""
    @State private var quantity = "1"
    @State private var fee = ""
    @State private var rate = "1"
    @State private var currency = "CNY"
    @State private var group = ""
    @State private var keys = ""
    @State private var selectedKeys = Set<String>()
    @State private var lot = ""
    @State private var newPhotos: [PhotosPickerItem] = []
    @State private var images: [String:Data] = [:]
    @State private var fetching = false
    @State private var preview: Data?
    @State private var mounted = false
    @State private var addingCategory = false
    @State private var deleting = false
    @State private var pad = false
    @FocusState private var focused: Bool
    var editing:Bool { s.data.transactions.contains { $0.id == entry.id } }
    var category:Category? { s.data.labels.first { $0.id == entry.categoryId } }
    var trading:Bool { s.book.trading }
    var kind:String { trading ? "trade" : entry.type }
    var available: [Lot] { s.data.inventory(entry.categoryId,excluding:entry.id,through:entry.date).available }
    var groups:[CategoryGroup] {
        s.data.groups.filter { g in
            s.settings.categoryGroupVisibility?[g.id] != false && s.data.labels.contains { $0.type == kind && g.categoryIds.contains($0.id) }
        }
    }
    var labels:[Category] {
        let active = groups.first { $0.id == group }
        return s.data.labels.filter { $0.type == kind && (active?.categoryIds.contains($0.id) ?? true) }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Picker("收支类型",selection:$entry.type) {
                        Text(trading ? "买入" : "支出").tag("expense")
                        Text(trading ? "卖出" : "收入").tag("income")
                    }.pickerStyle(.segmented).disabled(editing && trading)
                    amountPanel
                    categories
                    if trading { tradeFields }
                    extras
                    if editing { Button("删除本笔",role:.destructive) { deleting = true }.frame(maxWidth:.infinity) }
                }.padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor:.systemGroupedBackground))
            .navigationTitle(editing ? "编辑账目" : s.book.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存",systemImage:"checkmark") { save() }.disabled(fetching || category == nil || amount.isEmpty).buttonStyle(.glassProminent)
                }
                ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("完成") { focused = false } }
            }
            .safeAreaInset(edge:.bottom) { if pad && !focused { keypad } }
            .onAppear { setup() }
            .onChange(of:entry.type) { _,_ in
                group = ""
                if !trading { entry.categoryId = "" }
                defaults()
            }
            .onChange(of:newPhotos) { _,items in load(items) }
            .sheet(isPresented:$addingCategory) { CategoryEditor(existing:nil,initial:kind).ledgerAlert(s) }
            .sheet(isPresented:Binding(get:{preview != nil},set:{if !$0 { preview = nil }})) {
                if let preview, let image = UIImage(data:preview) { Image(uiImage:image).resizable().scaledToFit() }
            }
            .confirmationDialog("删除这条记录？",isPresented:$deleting,titleVisibility:.visible) {
                Button("删除",role:.destructive) {
                    if s.edit("删除账目",{ $0.transactions.modify([entry.id]) { $0.isDeleted = true } }) { dismiss() }
                }
            }
        }
    }
    var amountPanel:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(trading ? "单价 · \(currency)" : "金额 · CNY").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("计算器",systemImage:"plus.forwardslash.minus") { focused = false; pad.toggle() }.buttonStyle(.glass)
            }
            Button { focused = false; pad = true } label: {
                Text(amount.isEmpty ? "0.00" : amount).font(.system(.largeTitle,design:.rounded,weight:.bold))
                    .foregroundStyle(entry.income ? Color.incoming : Color.primary).minimumScaleFactor(0.45).lineLimit(1)
                    .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let result = try? Calculator.value(amount), amount != result.text {
                Text("= " + result.text).foregroundStyle(.secondary)
            }
        }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:.rect(cornerRadius:24))
    }
    var keypad:some View {
        let digits = ["7","8","9","÷","4","5","6","×","1","2","3","−",".","0","⌫","+"]
        return VStack(spacing:6) {
            HStack {
                Button("清空") { amount = "" }
                Spacer()
                Button("计算") { do { amount = try Calculator.value(amount).text } catch { s.error = error.localizedDescription } }
                Spacer()
                Button("收起") { pad = false }
            }.font(.subheadline.bold()).padding(.horizontal,12)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:7),count:4),spacing:7) {
                ForEach(digits,id:\.self) { digit in
                    Button {
                        if digit == "⌫" { if !amount.isEmpty { amount.removeLast() } }
                        else if amount.count < 42 { amount += digit == "−" ? "-" : digit }
                    } label: {
                        Text(digit).font(.title2.weight(.medium)).frame(maxWidth:.infinity,minHeight:CGFloat(min(60,max(38,s.settings.keypadHeight ?? 40))))
                            .background(Color(uiColor:.secondarySystemGroupedBackground),in:.rect(cornerRadius:14))
                    }.foregroundStyle("÷×−+⌫".contains(digit) ? Color.accentColor : .primary)
                }
            }
        }.padding(12).background(.regularMaterial,in:.rect(cornerRadius:26)).padding(.horizontal,8)
    }
    var categories: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("分类").font(.headline)
                Spacer()
                Button("新增分类",systemImage:"plus") { addingCategory = true }.font(.subheadline)
            }
            if !groups.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        Button("全部") { group = "" }.buttonStyle(.bordered)
                        ForEach(groups) { item in
                            Button(item.name) { group = item.id }.buttonStyle(.bordered).tint(group == item.id ? .accentColor : .secondary)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:min(6,max(3,s.settings.categoryRows ?? 5))),spacing:15) {
                ForEach(labels) { cat in
                    let selected = entry.categoryId == cat.id
                    Button {
                        if !selected { entry.categoryId = cat.id; defaults() }
                        if !trading { focused = false; pad = true }
                    } label: {
                        VStack(spacing:6) {
                            Image(systemName:cat.symbol).font(.title3).frame(width:45,height:45)
                                .foregroundStyle(selected ? Color.white : cat.hue)
                                .background(selected ? cat.hue : cat.hue.opacity(0.11),in:Circle())
                            Text(cat.name).font(.caption).lineLimit(1).foregroundStyle(selected ? cat.hue : Color.primary)
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
    @ViewBuilder var tradeFields:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Picker("币种",selection:$currency) { ForEach(currencies,id:\.self) { Text($0).tag($0) } }.onChange(of:currency) { old,new in
                    if editing && new == entry.currencyCode { rate = entry.exchangeRateToCny?.text ?? "1" }
                    else { updateRate() }
                }
                Text("数量")
                TextField("数量",text:$quantity).disabled(category?.card == true).keyboardType(.decimalPad).focused($focused)
                Text("费率 %")
                TextField("0",text:$fee).keyboardType(.decimalPad).focused($focused)
            }
            if currency != "CNY" {
                HStack {
                    Text("1 \(currency) =")
                    TextField("人民币汇率",text:$rate).keyboardType(.decimalPad).focused($focused)
                    Button("刷新") { s.perform {
                        let rates = try await Network.rates()
                        s.edit("",undo:false,sync:false) { $0.exchangeRates = rates }
                        updateRate()
                    } }
                }
            }
            if entry.income {
                if category?.card == true {
                    Text("选择要卖出的卡密").font(.headline)
                    ForEach(available) { batch in
                        ForEach(batch.keys) { key in
                            Button {
                                if !selectedKeys.insert(key.id).inserted { selectedKeys.remove(key.id) }
                                quantity = String(selectedKeys.count)
                            } label: { Label(key.value,systemImage:selectedKeys.contains(key.id) ? "checkmark.circle.fill" : "circle") }
                        }
                    }
                } else {
                    Picker("买入批次",selection:$lot) {
                        Text("先进先出").tag("")
                        if editing && entry.tradeAllocations != nil { Text("原分配").tag("_old") }
                        ForEach(available) { batch in
                            Text("\(batch.buy.time.formatted(date:.abbreviated,time:.omitted)) · 余 \(batch.remaining.text) · ¥\(batch.unitCost.rounded().text)").tag(batch.id)
                        }
                    }
                }
                Text("当前可售 \(available.reduce(Decimal.zero) { $0+$1.remaining }.text)").font(.caption).foregroundStyle(.secondary)
            } else if category?.card == true {
                TextField("每行输入一条卡密",text:$keys,axis:.vertical).lineLimit(3...10).focused($focused)
                    .onChange(of:keys) { _,_ in quantity = String(keyLines.count) }
            }
            if let preview = try? calculated() {
                LabeledContent("手续费",value:"¥" + (preview.tradeFeeAmount ?? 0).text)
                LabeledContent("实付 / 实收",value:s.data.display(preview.amount)).bold()
            }
        }.textFieldStyle(.roundedBorder).padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:.rect(cornerRadius:20))
    }
    var extras:some View {
        VStack(alignment:.leading,spacing:14) {
            DatePicker("日期",selection:Binding(get:{entry.time},set:{entry.date = $0.ms}))
            Divider()
            TextField("添加备注",text:$entry.note,axis:.vertical).focused($focused)
            if let notes = s.settings.categoryNotes?[entry.categoryId], !notes.isEmpty {
                ScrollView(.horizontal) { HStack { ForEach(notes,id:\.self) { note in Button(note) { entry.note = note }.buttonStyle(.bordered) } } }
            }
            PhotosPicker(selection:$newPhotos,maxSelectionCount:9,matching:.images) { Label("添加照片",systemImage:"photo.badge.plus") }.disabled(fetching)
            if fetching { ProgressView() }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(entry.attachments,id:\.self) { key in
                        VStack {
                            PhotoThumb(key:key,local:images[key]) { preview = $0 }
                            Button("移除",role:.destructive) { entry.attachments.removeAll { $0 == key } }.font(.caption)
                        }
                    }
                }
            }
        }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:.rect(cornerRadius:20))
    }
    func load(_ items:[PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        fetching = true
        Task {
            defer { fetching = false; newPhotos = [] }
            do {
                for item in items {
                    guard let bytes = try await item.loadTransferable(type:Data.self), let image = UIImage(data:bytes),
                          let jpg = image.jpegData(compressionQuality:0.82) else { throw LedgerError("无法读取图片") }
                    let key = uid()
                    images[key] = jpg
                    entry.attachments.append(key)
                }
            } catch { s.error = error.localizedDescription }
        }
    }
    var keyLines:[String] { keys.components(separatedBy:.newlines).map(\.trimmed).filter { !$0.isEmpty } }
    func setup() {
        guard !mounted else { return }
        mounted = true
        if entry.amount > 0 {
            let qty = entry.tradeQuantity ?? 1
            quantity = qty.text
            amount = trading && qty > 0 ? ((entry.originalGrossAmount ?? entry.tradeGrossAmount ?? entry.amount)/qty).rounded(8).text : entry.amount.text
            currency = entry.currencyCode ?? "CNY"
            fee = (entry.tradeFeeRate ?? 0).text
            rate = (entry.exchangeRateToCny ?? 1).text
            keys = (entry.tradeKeys ?? []).map(\.value).joined(separator:"\n")
            selectedKeys = Set((entry.tradeKeyAllocations ?? []).map(\.keyId))
            if editing && entry.tradeAllocations != nil { lot = "_old" }
        }
    }
    func defaults() {
        let cat = category
        currency = (entry.income ? cat?.sellCurrency : cat?.buyCurrency) ?? "CNY"
        fee = ((entry.income ? cat?.sellFeeRate : cat?.buyFeeRate) ?? 0).text
        selectedKeys = []
        keys = ""
        lot = ""
        quantity = cat?.card == true ? "0" : "1"
        updateRate()
    }
    func updateRate() {
        if currency == "CNY" { rate = "1" }
        else if let r = s.data.exchangeRates?.rates[currency], r > 0 { rate = (1/r).rounded(10).text }
        else { rate = "" }
    }
    func calculated() throws -> Entry {
        var row = entry
        if trading {
            guard let q = quantity.number, let f = fee.number, let r = rate.number else { throw LedgerError("请填写数量、费率和汇率") }
            let unit = try amount.number ?? Calculator.value(amount)
            try row.price(unit:unit,quantity:q,fee:f,currency:currency,rate:r)
            if r != entry.exchangeRateToCny || currency != entry.currencyCode {
                row.exchangeRateUpdatedAt = nowMS()
                row.exchangeRateSource = "manual"
            }
        } else { row.amount = try Calculator.value(amount) }
        return row
    }
    func save() {
        do {
            guard let cat = category, cat.type == kind else { throw LedgerError("请先选择分类") }
            var row = try calculated()
            if trading {
                row.tradeAllocations = nil
                row.tradeKeyAllocations = nil
                row.tradeKeys = nil
                if row.income {
                    let stock = s.data.inventory(row.categoryId,excluding:row.id,through:row.date)
                    if cat.card {
                        row.tradeKeyAllocations = stock.available.flatMap { batch in
                            batch.keys.filter { selectedKeys.contains($0.id) }.map { KeySale(buyTransactionId:batch.id,keyId:$0.id,value:$0.value) }
                        }
                        guard selectedKeys.count > 0, Decimal(row.tradeKeyAllocations?.count ?? 0) == row.tradeQuantity else { throw Inventory.insufficient }
                    }
                    let q = row.tradeQuantity ?? 0
                    let parts = lot == "_old" ? entry.tradeAllocations : (lot.isEmpty ? nil : [Allocation(buyTransactionId:lot,quantity:q)])
                    row.tradeAllocations = try stock.planSale(q,explicit:parts,keys:row.tradeKeyAllocations)
                } else if cat.card {
                    let other = Set(s.data.items.filter { $0.id != row.id && $0.categoryId == cat.id }.flatMap { ($0.tradeKeys ?? []).map(\.value) })
                    guard !keyLines.isEmpty, Set(keyLines).count == keyLines.count, other.isDisjoint(with:keyLines) else { throw LedgerError("请检查卡密是否为空或重复") }
                    row.tradeKeys = keyLines.map { value in entry.tradeKeys?.first { $0.value == value } ?? CardKey(value:value) }
                }
            }
            try s.save(row,images:images)
            dismiss()
        } catch { s.error = error.localizedDescription }
    }
}
struct PhotoThumb:View {
    @EnvironmentObject var s:Store
    var key:String
    var local:Data?
    var open:(Data)->Void
    @State private var data:Data?
    @State private var error:String?
    var body:some View {
        Button {
            if let data { open(data) } else { s.error = error }
        } label: {
            if let data, let photo = UIImage(data:data) { Image(uiImage:photo).resizable().scaledToFill().frame(width:92,height:92).clipShape(.rect(cornerRadius:14)) }
            else { Image(systemName:error == nil ? "photo" : "icloud.slash").frame(width:92,height:92) }
        }.task(id:key) {
            if let local { data = local; return }
            do { data = try await s.photo(key) } catch { self.error = error.localizedDescription }
        }
    }
}
