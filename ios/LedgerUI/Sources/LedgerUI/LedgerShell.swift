import LedgerCore
import SwiftUI

public struct LedgerShell: View {
    @Bindable private var model: LedgerHomeModel
    private let publishShortcuts: Bool
    @State private var selection = HomeSelection()
    @State private var keyboardVisible = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var slideEntry: Bool { model.settings["enableAnimations"]?.flag == true && !reduceMotion }

    public init(model: LedgerHomeModel, publishShortcuts: Bool = true) {
        self.model = model
        self.publishShortcuts = publishShortcuts
    }

    public var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            ZStack {
                Color.page.ignoresSafeArea()
                if model.reauthenticationRequired {
                    PendingAccountView(model: model)
                } else if model.input != nil {
                    if let state = model.onboarding {
                        OnboardingView(state: state, safe: safe)
                            .ignoresSafeArea(.container, edges: .vertical)
                    } else if model.book == nil {
                        ledgerManagement(safe: safe)
                    } else if let book = model.book, let timeline = model.timeline {
                        // Keep the native glass bar outside the page transition.
                        ZStack {
                            content(book: book, timeline: timeline, safe: safe)
                        }
                        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: model.tab)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: model.assistant)
                        bottomBar(book: book, width: geometry.size.width)
                        if model.tab == .home && selection.active {
                            HomeBatchView(model: model, selection: $selection, book: book, safe: safe)
                                .ignoresSafeArea(.container, edges: .vertical)
                        }
                    }
                }
                homeOverlays
                if let token = model.undoToken {
                    undoToast(token)
                        .transition(reduceMotion ? .opacity : .offset(y: 16).combined(with: .opacity))
                        .zIndex(3)
                }
                if model.tab == .settings && model.settingsDestination == .defaultLedger {
                    DefaultLedgerPicker(model: model).zIndex(4)
                }
                if model.tab == .settings, let state = model.preferences.bookSettings, state.presenting {
                    BookEditorView(model: model, state: state, safe: safe)
                        .ignoresSafeArea(.container, edges: .vertical)
                        .transition(state.form.original == nil ? .move(edge: .bottom) : .opacity).zIndex(5)
                }
                if model.tab == .settings, let state = model.preferences.categorySettings,
                    let catalog = state.catalog, catalog.id == model.currentLedgerID, state.panel != nil
                {
                    CategoryPanels(model: model, state: state, catalog: catalog, safe: safe)
                        .ignoresSafeArea(.container, edges: .vertical).zIndex(5)
                }
                if model.tab == .settings, let state = model.preferences.autoRecords {
                    AutoRecordEditor(state: state, model: model, accent: Color(uiColor: model.tint))
                }
                if model.tab == .settings, let state = model.preferences.shortcuts, state.presenting {
                    ShortcutEditor(state: state, accent: Color(uiColor: model.tint))
                        .transition(.opacity).zIndex(5)
                }
            }
            .animation(reduceMotion ? nil : LedgerMotion.sheet, value: model.routes.surface)
            .animation(reduceMotion ? nil : LedgerMotion.selection, value: model.undoToken != nil)
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .buttonStyle(.plain)
            .disabled(model.preferences.job == .logout)
            .foregroundStyle(Color.ink)
            .tint(Color(uiColor: model.tint))
        }
        .preferredColorScheme(model.themeMode == "dark" ? .dark : (model.themeMode == "light" ? .light : nil))
        .task {
            await LedgerShareFile.cleanPreviousSession()
            if model.input == nil { await model.refresh() }
            await model.preferences.run()
        }
        .task { await model.preferences.monitor() }
        // Like the original iOS bar, stay hidden through the entire keyboard dismissal.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
        }
        .onChange(of: model.homeMenu, initial: true) { _, menu in
            guard publishShortcuts, let menu else { return }
            UIApplication.shared.shortcutItems = menu.map { $0.item }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            model.refreshTimeZone()
        }
        .onChange(of: phase, initial: true) { _, next in model.preferences.active = next == .active }
        .onChange(of: model.tab) { _, tab in if tab != .home && selection.active { selection = HomeSelection() } }
        .onChange(of: model.currentLedgerID) { _, _ in selection = HomeSelection() }
        .alert(
            model.errorMessage ?? "",
            isPresented: Binding(
                get: { model.errorMessage != nil && model.preferences.autoRecords?.presenting != true },
                set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("确定") { model.errorMessage = nil }
        }
    }

    // Avoid scaling two full scroll surfaces and their live materials together.
    private var pageTransition: AnyTransition { reduceMotion ? .identity : .opacity }
    private var entryTransition: AnyTransition {
        reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.987))
    }

    @ViewBuilder private func content(book: HomeBook, timeline: HomeProjection, safe: EdgeInsets) -> some View {
        switch model.tab {
        case .home:
            HomeView(model: model, selection: $selection, book: book, timeline: timeline, safe: safe)
                .ignoresSafeArea(.container, edges: .vertical).transition(pageTransition)
        case .stats:
            if !model.assistant, let report = model.pages?.current.report {
                StatisticsView(
                    model: model, book: book,
                    report: report, safe: safe
                )
                .ignoresSafeArea(.container, edges: .vertical).transition(pageTransition)
            }
        case .ledgers: ledgerManagement(safe: safe).transition(pageTransition)
        case .settings:
            SettingsView(model: model, state: model.preferences, safe: safe)
                .ignoresSafeArea(.container, edges: .vertical).transition(pageTransition)
        }
        if model.assistantMounted {
            AssistantView(model: model, chat: model.chat, safe: safe)
                .ignoresSafeArea(.container, edges: .vertical)
                .zIndex(model.showingAssistant && model.chat.drawer ? 1 : 0)
                .opacity(model.showingAssistant ? 1 : 0)
                .allowsHitTesting(model.showingAssistant)
                .accessibilityHidden(!model.showingAssistant)
        }
    }

    @ViewBuilder private func ledgerManagement(safe: EdgeInsets) -> some View {
        if model.input != nil {
            LedgerManagementView(model: model, cards: model.ledgerCards, safe: safe)
                .ignoresSafeArea(.container, edges: .vertical)
        }
    }

    @ViewBuilder private var homeOverlays: some View {
        if model.routes.searchVisible, let book = model.book, let input = model.input {
            SearchView(model: model, book: book, input: input)
                .allowsHitTesting(!model.routes.searchCovered)
                .accessibilityHidden(model.routes.searchCovered)
                .transition(.move(edge: .bottom))
        }
        if case .budget = model.overlay, let book = model.book {
            BudgetView(model: model, money: book.money).transition(.move(edge: .bottom))
        }
        if case .images(let keys) = model.overlay {
            AttachmentViewer(keys: keys, load: model.attachment, close: { model.overlay = nil })
                .transition(.opacity)
        }
        if let request = model.routes.entry, let input = model.entryInput, let current = model.currentLedgerID {
            EntryView(
                model: model, input: input, current: model.entryTarget ?? current, type: request.type,
                original: request.original, clipboardImage: model.entryClipboard, prefill: model.entryPrefill
            )
            .id(request.original?.recordID ?? "new")
            .transition(slideEntry ? .move(edge: .bottom) : entryTransition)
            .zIndex(model.tab == .settings ? 6 : 0)
        }
        if case .syncLog = model.overlay {
            SyncLogView(model: model).transition(.move(edge: .bottom)).zIndex(5)
        }
    }

    private func bottomBar(book: HomeBook, width: CGFloat) -> some View {
        let hidden = model.routes.hidesBar || model.assistantKeyboardVisible || keyboardVisible
        // The parent geometry is safe-area width. Only the bottom anchor uses the host edge.
        return NativeBottomBar(
            model: model, selectedTab: model.tab, assistant: model.assistant,
            trading: book.trading, visible: !hidden, themeMode: model.themeMode, tint: model.tint
        )
        .frame(width: min(440, max(0, width - 32)), height: 64)
        .allowsHitTesting(!hidden)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func undoToast(_ token: UUID) -> some View {
        HStack {
            Text("已删除，撤回？").font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.ink)
            Spacer()
            Button("撤销") {
                let rows = model.undoRows
                Task { _ = await model.update(rows, changes: ["isDeleted": .bool(false)]) }
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Color(uiColor: model.tint))
            .padding(.horizontal, 8).frame(height: 28)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .ledgerGlass(in: RoundedRectangle(cornerRadius: 16), interactive: false)
        .padding(.horizontal, 16).padding(.bottom, 80)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .task(id: token) {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            model.expireUndo(token)
        }
    }
}
