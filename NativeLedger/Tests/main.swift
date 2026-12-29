import Foundation

var assertions = 0
func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
    guard try condition() else { fatalError(message) }
    assertions += 1
}
func rejects(_ action: () throws -> Void) -> Bool {
    do { try action(); return false } catch { return true }
}

try check(Calculator.value("0.10+0.20") == Decimal(string:"0.3"), "decimal arithmetic")
try check(Calculator.value("5+3×6÷2") == 14, "operator precedence")
check(rejects { _ = try Calculator.value("7÷0") }, "zero divisor")
check(rejects { _ = try Calculator.value("2..3") }, "malformed number")

let legacy = Data(#"""
{"ledgers":[{"id":"L","name":"生活","themeColor":"#007AFF","createdAt":1}],
 "categories":[{"id":"c","ledgerId":"L","name":"餐饮","icon":"Coffee","type":"expense","order":0}],
 "transactions":[{"id":"1","ledgerId":"L","amount":5.33,"type":"expense","categoryId":"c","createdAt":10,"date":10,"attachments":["k"],"note":"午餐,\"面\"\n加蛋"}],
 "settings":{"authSession":{"token":"DO-NOT-SHARE"},"aiConfig":{"apiKey":"DO-NOT-SHARE"},"webdavPass":"DO-NOT-SHARE","themeMode":"dark"}}
"""#.utf8)
var local = try Exchange.read(legacy)
check(local.book.name == "生活" && local.items.count == 1, "PWA migration")
let redacted = try JSONEncoder().encode(local)
check(!String(decoding:redacted,as:UTF8.self).contains("DO-NOT-SHARE"), "credentials leaked")
let csv = try Exchange.csv(local, entries:local.items)
var copy = local
copy.transactions = []
copy = try Exchange.importCSV(csv, into:copy)
check(copy.items.first?.note == local.items.first?.note, "quoted CSV")
check(copy.items.first?.amount == local.items.first?.amount && local.items.first?.amount == Decimal(string:"5.33"), "decimal CSV")
try check(Exchange.importCSV(csv,into:copy).items.count == 1, "CSV deduplication")
check(rejects { _ = try Exchange.importCSV(Data("Category,Amount\nabc,-5".utf8),into:local) }, "bad CSV is atomic")
local.transactions.append(local.transactions[0])
check(rejects { try Exchange.validate(local) }, "duplicate identifiers")
local.transactions.removeLast()
let cloud = Data(#"""
{"ledgers":[{"id":"L","name":"云端","theme_color":"#333333","created_at":1,"updated_at":45,"is_deleted":0}],
 "categories":[],"groups":[{"id":"g","ledger_id":"L","category_ids":"[\"c\"]","name":"吃","order":1,"is_deleted":0}],
 "transactions":[{"id":"1","ledger_id":"L","type":"expense","category_id":"c","amount":5.33,"date":10,"created_at":10,"updated_at":77,"is_deleted":1,"attachments":"[\"k\"]"}],
 "settings":{"updated_at":55,"data":"{\"themeMode\":\"light\"}"}}
"""#.utf8)
let remote = try Exchange.read(cloud, cloud:true)
local.merge(remote)
check(local.book.name == "云端" && local.items.isEmpty && local.transactions.count == 1, "cloud tombstone")
check(local.groups.first?.categoryIds == ["c"] && local.settings.themeMode == "light", "cloud settings")
local.merge(copy)
check(local.items.isEmpty, "older edit must not resurrect a deletion")
check(Network.changes(local.transactions,remote.transactions).isEmpty,"idempotent sync")
local.saveGroup(CategoryGroup(id:"new",ledgerId:"L",name:"新分组",categoryIds:["c"]))
check(local.groups.filter { $0.categoryIds.contains("c") }.count == 1,"exclusive groups")

var cal = Period.calendar
cal.timeZone = TimeZone(secondsFromGMT:0)!
func day(_ m:Int,_ d:Int) -> Date { cal.date(from:DateComponents(year:2024,month:m,day:d,hour:9))! }
copy.settings.autoRecords = [Rule(id:"rent",name:"租金",ledgerId:"L",type:"expense",categoryId:"c",amount:900,schedule:Schedule(dayOfMonth:31),createdAt:day(1,30).ms)]
check(copy.runRules(through:day(3,31),calendar:cal) == 3,"month-end catch-up")
check(copy.items.contains { $0.id == "auto_rent_20240229" }, "leap day")
check(copy.runRules(through:day(3,31),calendar:cal) == 0,"rule is idempotent")
let range = Period.month.bounds(day(2,8))
var edge = copy.items[0]
edge.date = range.end.ms
check(Period.month.rows([edge],day(2,8)).isEmpty,"half-open interval")

var buy = Entry(id:"buy",ledgerId:"l",amount:0,type:"expense",categoryId:"key",date:1)
try buy.price(unit:10,quantity:2,fee:5,currency:"USD",rate:7)
check(buy.amount == 147 && buy.tradeFeeAmount == 7,"FX and fees")
var sell = Entry(id:"sell",ledgerId:"l",amount:0,type:"income",categoryId:"key",date:2)
try sell.price(unit:100,quantity:1,fee:1,currency:"CNY",rate:1)
let fifo = Inventory([sell,buy])
check(fifo.quantity == 1 && fifo.profits["sell"] == Decimal(string:"25.50"),"realized P&L")
check(rejects { _ = try fifo.planSale(2) }, "oversell")
buy.tradeKeys = [CardKey(id:"a",value:"A"),CardKey(id:"b",value:"B")]
sell.tradeKeyAllocations = [KeySale(buyTransactionId:"buy",keyId:"a",value:"A")]
var duplicate = sell
duplicate.id = "sell2"
duplicate.date = 3
let stock = Inventory([buy,sell,duplicate])
check(stock.invalid == ["sell2"] && stock.available.first?.keys.first?.id == "b","duplicate key sale")
check(!Network.validKey("../secret") && Network.validKey(uid()),"media key safety")
var transfer = copy
let target = Category(id:"target",ledgerId:"L",name:"饮食",type:"expense")
transfer.categories.put(target)
transfer.settings.categoryNotes = ["c":["拿铁","面包"],"target":["面包"]]
transfer.saveGroup(CategoryGroup(ledgerId:"L",name:"餐饮",categoryIds:["c"]))
try transfer.transfer(transfer.categories[0],to:target)
check(transfer.groups[0].categoryIds == ["target"],"group ownership follows category")
check(transfer.settings.categoryNotes?["target"] == ["面包","拿铁"],"notes follow category")
check(transfer.settings.autoRecords?.first?.categoryId == "target","rule follows category")
check(transfer.items.allSatisfy { $0.categoryId == "target" },"all transactions transferred")
var fractional = buy
try fractional.price(unit:1,quantity:3,fee:Decimal(string:"0.4")!,currency:"CNY",rate:1)
check(Lot(buy:fractional,remaining:3,keys:[]).unitCost == 1,"PWA per-unit fee rounding")
print("Passed \(assertions) native ledger assertions")
