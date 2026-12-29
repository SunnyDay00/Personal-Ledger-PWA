import SwiftUI
import Combine

extension Color {
    init(hex:String) {
        let raw = UInt64(hex.trimmingCharacters(in:CharacterSet(charactersIn:"#")),radix:16) ?? 0x007AFF
        self.init(red:Double((raw >> 16) & 255)/255,green:Double((raw >> 8) & 255)/255,blue:Double(raw & 255)/255)
    }
    static let incoming = Color(red:0.02,green:0.58,blue:0.41)
    static let outgoing = Color(red:0.94,green:0.32,blue:0.23)
}
let palette = ["#007AFF","#008C83","#0B7285","#6355CE","#A84D85","#D65742","#BA7200","#607D37"]
let symbols = ["fork.knife","cup.and.saucer.fill","cart.fill","basket.fill","bag.fill","house.fill","car.fill","bus.fill","tram.fill","airplane","fuelpump.fill","bolt.fill","phone.fill","wifi","desktopcomputer","headphones","gamecontroller.fill","film.fill","music.note","soccerball","book.fill","graduationcap.fill","briefcase.fill","cross.case.fill","pills.fill","heart.fill","gift.fill","tshirt.fill","creditcard.fill","banknote.fill","chart.line.uptrend.xyaxis","dollarsign.circle.fill","shippingbox.fill","key.fill","pawprint.fill","tag.fill","ellipsis.circle.fill"]
extension Category {
    var symbol: String {
        let map = ["Coffee":1,"Pizza":0,"Utensils":0,"Cup":1,"IceCream":1,"Carrot":3,"Truck":2,"ShoppingBag":4,"Smartphone":12,"Shirt":27,"Home":5,"Smile":25,"Tv":14,"Train":8,"Car":6,"Bus":7,"Droplet":10,"MapPin":6,"Tool":6,"Film":17,"Gamepad":16,"CreditCard":28,"Map":9,"Users":25,"Github":34,"Key":33,"Zap":11,"Wifi":13,"Shield":5,"Phone":12,"Activity":23,"Thermometer":24,"Heart":25,"Book":20,"BookOpen":20,"PenTool":21,"Gift":26,"TrendingUp":30,"TrendingDown":30,"Briefcase":22,"Clock":29,"Award":31,"FileText":29,"PlusCircle":31,"Package":32,"Boxes":32]
        if symbols.contains(icon) || icon.contains(".") { return icon }
        return symbols[map[icon] ?? 35]
    }
    var hue: Color { Color(hex:palette[abs(order % palette.count)]) }
}
extension View {
    func ledgerAlert(_ store:Store) -> some View {
        alert("个人记账本",isPresented:Binding(get:{store.error != nil},set:{ if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}
@MainActor final class QuickDelegate: NSObject, UIApplicationDelegate {
    static var pending: String?
    func application(_ application:UIApplication, configurationForConnecting session:UISceneSession,
                     options:UIScene.ConnectionOptions) -> UISceneConfiguration {
        Self.pending = options.shortcutItem?.type
        let config = UISceneConfiguration(name:nil,sessionRole:session.role)
        config.delegateClass = QuickScene.self
        return config
    }
}
@MainActor final class QuickScene: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene:UIWindowScene, performActionFor shortcutItem:UIApplicationShortcutItem,
                     completionHandler:@escaping (Bool)->Void) {
        QuickDelegate.pending = shortcutItem.type
        NotificationCenter.default.post(name:.init("QuickEntry"),object:nil)
        completionHandler(true)
    }
}

@main struct LedgerApp: App {
    @UIApplicationDelegateAdaptor(QuickDelegate.self) var delegate
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            Root().environmentObject(store)
                .environment(\.locale,Locale(identifier:"zh_CN"))
                .environment(\.legibilityWeight,store.settings.fontContrast == "high" ? .bold : nil)
                .tint(Color(hex:store.settings.customThemeColor ?? store.book.themeColor))
                .preferredColorScheme(store.settings.themeMode == "dark" ? .dark : store.settings.themeMode == "light" ? .light : nil)
        }
    }
}
struct Root: View {
    @EnvironmentObject var s: Store
    @Environment(\.scenePhase) var phase
    @State private var tab = 0
    @State private var login = false
    @State private var creating = false
    @State private var restoring = false
    @State private var unlocked = true
    private let timer = Timer.publish(every:15,on:.main,in:.common).autoconnect()
    func resume() {
        unlocked = !s.locked
        s.tick()
        guard !s.locked, !s.loading, let key = QuickDelegate.pending,
              let action = s.settings.homeQuickActions?.first(where: { $0.id == key }),
              s.data.books.contains(where: { $0.id == action.ledgerId }) else { return }
        QuickDelegate.pending = nil
        tab = 0
        s.select(action.ledgerId)
        s.newEntry(action.type)
    }
    var body: some View {
        Group {
            if s.loading { ProgressView("正在检查本机账本…") }
            else if s.failed {
                ContentUnavailableView {
                    Label("未能读取账本",systemImage:"externaldrive.badge.exclamationmark")
                } description: { Text("原数据已保留。请解锁设备并重试，切勿卸载旧版。") }
                actions: { Button("重试") { Task { await s.start(retry:true) } } }
            } else if s.locked || !unlocked {
                NavigationStack { AccountView() }
            } else if !s.device.welcomed || s.data.books.isEmpty {
                welcome
            } else {
                TabView(selection:$tab) {
                    Tab("明细",systemImage:"list.bullet.rectangle",value:0) { HomeView() }
                    Tab("统计",systemImage:"chart.pie.fill",value:1) { Statistics() }
                    Tab("助手",systemImage:"sparkles",value:2) { AssistantView() }
                    Tab("设置",systemImage:"gearshape.fill",value:3) { SettingsView() }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
                .sheet(item:$s.compose) { item in EntryEditor(entry:item).ledgerAlert(s) }
                .alert("迁移结果",isPresented:Binding(get:{s.notice != nil},set:{ if !$0 { s.notice = nil } })) {
                    Button("好") { s.notice = nil }
                } message: { Text(s.notice ?? "") }
            }
        }
        .overlay {
            if phase != .active { Rectangle().fill(.regularMaterial).ignoresSafeArea().allowsHitTesting(false) }
        }
        .task { await s.start(); resume() }
        .onChange(of:phase) { _,p in if p == .active { resume() } }
        .onChange(of:s.secrets.session) { _,_ in unlocked = !s.locked }
        .onChange(of:s.device.owner) { _,_ in unlocked = !s.locked }
        .onReceive(timer) { _ in if phase == .active { resume() } }
        .onReceive(NotificationCenter.default.publisher(for:.init("QuickEntry"))) { _ in resume() }
        .ledgerAlert(s)
    }
    var welcome: some View {
        VStack(spacing:24) {
            Spacer()
            Image(systemName:"book.closed.fill").font(.system(size:64)).foregroundStyle(.tint)
                .padding(32).glassEffect(.regular,in:.rect(cornerRadius:38))
            Text("个人记账本").font(.largeTitle.bold())
            Text("账目保存在本机。\n已有账本？先从备份或账号恢复。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Spacer()
            Button { creating = true } label: { Text("创建第一个账本").frame(maxWidth:.infinity) }
                .buttonStyle(.glassProminent).controlSize(.large)
            HStack(spacing:18) {
                Button("导入备份") { restoring = true }
                Button("登录或注册") { login = true }
            }.buttonStyle(.glass).controlSize(.large)
        }
        .padding(30)
        .background(LinearGradient(colors:[.accentColor.opacity(0.18),.clear,.teal.opacity(0.08)],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea())
        .sheet(isPresented:$creating) { BookEditor(existing:nil).ledgerAlert(s) }
        .sheet(isPresented:$login) { NavigationStack { AccountView() }.ledgerAlert(s) }
        .sheet(isPresented:$restoring) { NavigationStack { DataView() }.ledgerAlert(s) }
    }
}
struct BookMenu: View {
    @EnvironmentObject var s:Store
    @State private var manage = false
    var body: some View {
        Menu {
            ForEach(s.data.books) { book in
                Button { s.select(book.id) } label: { Label(book.name,systemImage:book.id == s.book.id ? "checkmark" : "book.closed") }
            }
            Divider()
            Button("管理账本",systemImage:"books.vertical") { manage = true }
        } label: {
            HStack(spacing:5) { Text(s.book.name).lineLimit(1); Image(systemName:"chevron.down").font(.caption.bold()) }
        }
        .sheet(isPresented:$manage) { NavigationStack { BooksView() }.ledgerAlert(s) }
    }
}
struct RangeBar: View {
    @EnvironmentObject var s:Store
    var body: some View {
        VStack(spacing:12) {
            Picker("统计周期",selection:$s.period) {
                ForEach(Period.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Button { move(-1) } label: { Image(systemName:"chevron.left").frame(width:28,height:28) }.accessibilityLabel("上个周期")
                Spacer()
                Menu {
                    Button("回到本\(s.period.title)") { s.anchor = Date() }
                    ForEach(-6..<7,id:\.self) { i in
                        let date = offset(i)
                        Button(title(date)) { s.anchor = date }
                    }
                } label: { Text(title(s.anchor)).font(.headline.monospacedDigit()).foregroundStyle(.primary) }
                Spacer()
                Button { move(1) } label: { Image(systemName:"chevron.right").frame(width:28,height:28) }.accessibilityLabel("下个周期")
            }.buttonStyle(.borderless)
        }
    }
    func title(_ date:Date) -> String {
        let range = s.period.bounds(date)
        switch s.period {
        case .week: return range.start.formatted(.dateTime.year().month().day()) + " – " + range.end.addingTimeInterval(-1).formatted(.dateTime.month().day())
        case .month: return date.formatted(.dateTime.year().month(.wide))
        case .year: return date.formatted(.dateTime.year())
        }
    }
    func offset(_ n:Int) -> Date { Period.calendar.date(byAdding:s.period.component,value:n,to:s.anchor) ?? s.anchor }
    func move(_ n:Int) { s.anchor = offset(n) }
}
