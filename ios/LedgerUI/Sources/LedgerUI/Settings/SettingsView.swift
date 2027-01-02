import LedgerCore
import SwiftUI

struct SettingsView: View {
    let model: LedgerHomeModel
    @Bindable var state: SettingsModel
    let safe: EdgeInsets
    @Namespace private var settingsZoom
    @State private var openedRow: SettingsDestination?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var subpage: SettingsDestination? {
        switch state.destination {
        case .security, .ai, .ledgers, .categories, .autoRecords, .storage, .history, .theme, .layout, .shortcuts,
            .about:
            state.destination
        default: nil
        }
    }
    private func title(_ subpage: SettingsDestination?) -> String {
        switch subpage {
        case .security: "云同步与备份"
        case .ai: "AI 助手"
        case .ledgers: "账本管理"
        case .categories: "分类管理"
        case .autoRecords: "自动记录"
        case .storage: "存储空间"
        case .history: "操作历史"
        case .theme: "主题设置"
        case .shortcuts: "快捷方式"
        case .about: "关于"
        case .layout: "界面布局"
        default: "设置"
        }
    }
    private var accent: Color { Color(uiColor: model.tint) }
    private var books: [Fields] { model.input?.books ?? [] }
    private var separator: some View { Color.disc.frame(height: 1) }
    private var automatic: String {
        guard let data = model.input, data.automaticCount > 0 else { return "未设置" }
        return "\(data.activeCount) 启用 / \(data.automaticCount) 个"
    }
    private var strength: Int { model.appearance.strength }

    var body: some View {
        NavigationStack(path: navigation) {
            page(nil)
                .navigationDestination(for: SettingsDestination.self) { destination in
                    if openedRow == destination && !reduced {
                        page(destination).navigationTransition(
                            .zoom(sourceID: destination.rawValue, in: settingsZoom))
                    } else {
                        page(destination)
                    }
                }
        }
        // Present from the visible settings container even if the export row
        // has scrolled off screen before the system lays out its popover.
        .confirmationDialog(
            "导出数据 (JSON)",
            isPresented: Binding(
                get: { state.exportOptions != nil }, set: { if !$0 { state.exportOptions = nil } }),
            titleVisibility: .visible, presenting: state.exportOptions
        ) { scope in
            Button("移除凭据后导出（默认）") { state.start(.export(.standard, scope)) }
                .keyboardShortcut(.defaultAction)
            Button("完整导出（含凭据）", role: .destructive) { state.confirmation = .fullExport(scope) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("默认移除登录凭据、WebDAV 配置和 API 密钥。两种文件都包含账目、备注和已有商品卡密，不含图片原件和 AI 对话。")
        }
        .sheet(item: $state.jsonShare) { file in LedgerActivitySheet(file: file) }
        .alert(item: $state.confirmation) { request in
            let message = request.message.map { Text($0) }
            let confirm: Alert.Button =
                request.destructive
                ? .destructive(Text("确定")) { state.confirm(request) }
                : .default(Text("确定")) { state.confirm(request) }
            return Alert(
                title: Text(request.title), message: message, primaryButton: .cancel(Text("取消")),
                secondaryButton: confirm)
        }
    }

    // Keep the settings list mounted. A system back gesture uses the same
    // cleanup as the visible back button, only once the pop is committed.
    private var navigation: Binding<[SettingsDestination]> {
        Binding(
            get: { subpage.map { [$0] } ?? [] },
            set: { path in
                if path.isEmpty && subpage != nil { state.navigate(nil) }
            })
    }

    private func page(_ subpage: SettingsDestination?) -> some View {
        ZStack(alignment: .top) {
            if subpage == .categories, let page = state.categorySettings {
                CategorySettingsView(model: model, state: page, safe: safe)
                    .task(id: model.input?.generation) { await page.load() }
                    .id(model.currentLedgerID)
            } else {
                ScrollView {
                    if subpage == .about {
                        aboutSettings.padding(.horizontal, 16).padding(.top, safe.top + 72)
                            .padding(.bottom, safe.bottom + 96 + 40)
                    } else if subpage == .theme || subpage == .layout {
                        VStack(spacing: 24) {
                            if subpage == .theme { themeSettings } else { layoutSettings }
                        }.padding(.horizontal, 32).padding(.top, safe.top + 72 + 16)
                            .padding(.bottom, safe.bottom + 96 + 40 + 24)
                    } else if subpage == .shortcuts, let page = state.shortcuts {
                        group("桌面快捷方式") { ShortcutRows(state: page, accent: accent) }
                            .padding(.horizontal, 16).padding(.top, safe.top + 72 + 16)
                            .padding(.bottom, safe.bottom + 96 + 40)
                    } else if subpage == .history {
                        OperationHistoryView(state: state, generation: model.input?.generation)
                            .padding(.horizontal, 16).padding(.top, safe.top + 72 + 16)
                            .padding(.bottom, safe.bottom + 96 + 32)
                    } else if subpage == .storage, let page = state.imageCache {
                        ImageCacheView(state: page)
                            .padding(.horizontal, 16).padding(.top, safe.top + 72 + 16)
                            .padding(.bottom, safe.bottom + 96)
                            .task(id: model.input?.generation) { await page.load() }
                    } else if subpage == .autoRecords, let page = state.autoRecords {
                        AutoRecordsView(state: page, accent: accent)
                            .padding(.horizontal, 16).padding(.top, safe.top + 72 + 12).padding(
                                .bottom, safe.bottom + 96 + 40)
                    } else if subpage == .ledgers, let page = state.bookSettings {
                        BookSettingsView(model: model, state: page)
                            .padding(.horizontal, 16).padding(.top, safe.top + 72 + 16).padding(
                                .bottom, safe.bottom + 96)
                    } else if subpage == .ai, let editor = state.assistantEditor {
                        AssistantSettingsView(editor: editor, accent: accent)
                            .padding(.horizontal, 16).padding(.top, safe.top + 72).padding(
                                .bottom, safe.bottom + 96 + 32
                            )
                            .task(id: model.input?.generation) { await editor.load() }
                    } else {
                        VStack(spacing: 24) {
                            if subpage == .security { SecurityView(model: model, state: state) } else { root }
                        }.padding(.horizontal, 16).padding(.top, safe.top + 72 + 16).padding(
                            .bottom, safe.bottom + 96)
                    }
                }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
            header(subpage)
        }.background(Color.page)
            // NavigationStack installs a new safe area. The original header already uses safe.top.
            .ignoresSafeArea(.container, edges: .vertical)
            .toolbar(.hidden, for: .navigationBar)
    }

    private func header(_ subpage: SettingsDestination?) -> some View {
        ZStack {
            Text(title(subpage)).font(.system(size: 16, weight: .semibold))
            HStack {
                if subpage != nil {
                    Button {
                        state.navigate(nil)
                    } label: {
                        HStack(spacing: 4) {
                            LedgerIcon("ChevronLeft", 20)
                            Text("返回").font(.system(size: 16))
                        }
                    }.foregroundStyle(accent)
                }
                Spacer()
                if subpage == nil { SettingsCloudButton(model: model) }
                if subpage == .shortcuts, let page = state.shortcuts, page.canCreate {
                    Button("新建") { page.open() }
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(accent)
                        .disabled(page.disabled)
                }
                if subpage == .autoRecords, let page = state.autoRecords {
                    Button("新建") { page.open() }
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(accent)
                        .disabled(page.busy || model.saving)
                }
                if subpage == .ledgers, let page = state.bookSettings {
                    Button("新建") { page.open(nil) }
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(accent)
                        .disabled(page.busy || model.saving)
                }
            }.padding(.horizontal, 16)
        }.frame(height: 56).padding(.top, safe.top)
            .background(Color.page.opacity(0.8)).background(.ultraThinMaterial)
            .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
    }

    @ViewBuilder private var root: some View {
        group("同步与备份") {
            row("Cloud", "云同步与备份", model.input?.account?.username ?? "本地模式", .security)
            separator
            row("FileText", "同步日志", "", nil)
        }
        group("管理") {
            row("Sparkles", "AI 助手", "DeepSeek", .ai)
            separator
            row("Book", "多账本管理", "\(books.count)个", .ledgers)
            separator
            let selected = books.first { $0.recordID == model.settings["defaultLedgerId"]?.string }
            row("Bookmark", "默认账本", selected?["name"]?.string ?? "上次使用", .defaultLedger)
            separator
            row("Grid", "分类管理", "", .categories)
            separator
            row("Clock", "自动记录", automatic, .autoRecords)
            separator
            row("Image", "图片缓存", "", .storage)
            separator
            row("ClipboardList", "操作历史", "", .history)
        }
        group("个性化") {
            row("Palette", "主题设置", model.appearance.mode.summary, .theme)
            separator
            row("Zap", "快捷方式", "\(model.input?.shortcutCount ?? 0)/4", .shortcuts)
            separator
            let enabled = model.appearance.haptics
            toggle("Smartphone", "震动反馈", enabled) { on in
                state.changeAppearance(.haptics(on))
            }
            if enabled { hapticSlider }
            separator
            toggle("Type", "字体增强", model.appearance.layout.highContrast, "加深文字颜色，提高对比度") {
                state.changeAppearance(.contrast($0))
            }
            separator
            row("Layout", "界面布局", "键盘/网格", .layout)
            separator
            toggle("Volume2", "操作音效", model.appearance.sound) {
                state.changeAppearance(.sound($0))
            }
        }
        group("其他") {
            row("Download", "导出数据 (JSON)", "", .export)
                .disabled(state.busy || model.saving)
            separator
            toggle("Terminal", "调试模式", model.settings["debugMode"]?.flag == true) {
                state.start(.debug($0))
            }.disabled(state.busy || model.saving)
            separator
            row("Info", "关于", "", .about)
        }
        group("退出与重置") {
            VStack(alignment: .leading, spacing: 12) {
                Text("清空本地数据并移除 D1+KV / WebDAV 配置，恢复到首次使用状态。")
                    .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                Button {
                    state.requestReset()
                } label: {
                    Text("退出并清空本地数据").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44).background(
                            Color.negative, in: RoundedRectangle(cornerRadius: 12))
                }.disabled(state.busy || model.saving)
            }.padding(16)
        }
    }

    private var hapticSlider: some View {
        VStack(spacing: 4) {
            HStack {
                Text("强度")
                Spacer()
                Text(["弱", "中", "强"][strength - 1])
                    .fontWeight(.medium).foregroundStyle(accent)
            }.padding(.bottom, 4)
            Slider(
                value: Binding(
                    get: { Double(strength) }, set: { state.changeAppearance(.strength(Int($0.rounded()))) }
                ), in: 1...3, step: 1
            ).accessibilityLabel("强度").accessibilityValue(["弱", "中", "强"][strength - 1])
            HStack {
                Text("弱")
                Spacer()
                Text("中")
                Spacer()
                Text("强")
            }.padding(.horizontal, 4).foregroundStyle(Color(0x9ca3af))
        }.font(.system(size: 10)).foregroundStyle(Color.secondaryInk).padding(.horizontal, 16)
            .padding(.bottom, 16)
    }
    func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).tracking(0.6).foregroundStyle(
                Color.secondaryInk)
            VStack(spacing: 0, content: content).originalCard()
        }
    }
    private func label(_ icon: String, _ title: String, _ caption: String = "") -> some View {
        HStack(spacing: 12) {
            LedgerIcon(icon, 16).foregroundStyle(accent).frame(width: 28, height: 28)
                .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                if !caption.isEmpty { Text(caption).font(.system(size: 10)).foregroundStyle(Color.secondaryInk) }
            }
        }
    }
    private func row(_ icon: String, _ title: String, _ detail: String, _ destination: SettingsDestination?)
        -> some View
    {
        Button {
            if let destination {
                openedRow = destination
                state.navigate(destination)
            } else {
                model.overlay = .syncLog
            }
        } label: {
            HStack(spacing: 8) {
                label(icon, title).layoutPriority(1)
                Spacer(minLength: 0)
                if !detail.isEmpty {
                    Text(detail).lineLimit(1).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                }
                LedgerIcon("ChevronRight", 16).foregroundStyle(Color.secondaryInk.opacity(0.5))
            }.padding(16).contentShape(Rectangle())
        }
        .buttonStyle(LedgerPressStyle(scale: 0.985))
        .matchedTransitionSource(id: destination?.rawValue ?? "syncLog", in: settingsZoom)
    }
    private func toggle(
        _ icon: String, _ title: String, _ on: Bool, _ caption: String = "", change: @escaping (Bool) -> Void
    ) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { change($0) })) { label(icon, title, caption) }
            .padding(.horizontal, 16).frame(minHeight: 60)
    }
}

struct SettingsCloudButton: View {
    let model: LedgerHomeModel
    var full = false
    var body: some View {
        let indicator = SyncIndicator(input: model.input, status: model.syncStatus)
        Button {
            if model.input?.loggedIn == true {
                model.overlay = .syncLog
            } else {
                model.errorMessage = "请先在“设置 > 云同步与备份”登录账号。"
            }
        } label: {
            HStack(spacing: 8) {
                if indicator.icon == "RefreshCw" {
                    LedgerIcon(indicator.icon, 20).foregroundStyle(indicator.color).ledgerActivityRotation()
                } else {
                    LedgerIcon(indicator.icon, 20).foregroundStyle(indicator.color)
                }
                if full { Text(indicator.label).lineLimit(1).font(.system(size: 14, weight: .medium)) }
            }.padding(full ? 12 : 8).frame(maxWidth: full ? .infinity : nil)
                .ledgerGlass(in: RoundedRectangle(cornerRadius: full ? 12 : 18))
                .overlay(alignment: .topTrailing) {
                    if indicator.count > 0 {
                        Text(indicator.count > 9 ? "9+" : "\(indicator.count)").font(
                            .system(size: 10, weight: .bold)
                        )
                        .foregroundStyle(.white).padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                        .background(Color(0xf97316), in: Capsule()).offset(x: 4, y: -4)
                    }
                }
        }.accessibilityLabel(indicator.label)
    }
}
