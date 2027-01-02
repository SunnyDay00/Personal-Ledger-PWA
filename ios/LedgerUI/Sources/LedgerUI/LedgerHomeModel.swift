import LedgerCore
import Observation
import SwiftUI
import UIKit

public enum LedgerTab: String, Sendable { case home, stats, ledgers, settings }
public enum LedgerOverlay {
    case add(LedgerEntryType)
    case edit(Fields)
    case budget, search, syncLog
    case images([String])
}

public struct LedgerSyncStatus: Sendable {
    public var online = true
    public var syncing = false
    public var error: String?
    public init() {}
}

@MainActor @Observable public final class LedgerHomeModel {
    private let database: LedgerDatabase
    @ObservationIgnored private(set) lazy var preferences = SettingsModel(home: self, database: database)
    public var settingsDestination: SettingsDestination? {
        get { preferences.destination }
        set { preferences.navigate(newValue) }
    }
    func clearSession() {
        revision += 1
        onboarding?.close()
        onboarding = nil
        budgetWrite?.cancel()
        historyWrite?.cancel()
        navigationWrite?.cancel()
        budgetSerial += 1
        historySerial += 1
        budgetWrite = nil
        historyWrite = nil
        navigationWrite = nil
        chat.close()
        chat = AssistantModel(home: self, database: database)
        preferences.reset()
        assistantMounted = false
        assistantKeyboardVisible = false
        assistant = false
        tab = .home
        overlay = nil
        routes = HomeRoutes()
        jumpID = nil
        savedEntry = nil
        undoRows = []
        undoToken = nil
        query = HomeQuery()
        stats = StatsSelection()
        ledgerDraft = LedgerDraft()
        newlyCreatedID = nil
        pendingShortcut = nil
        homeMenu = []
        input = nil
        book = nil
        pages = nil
        ledgerCards = []
        history = []
        budget = LedgerBudget(nil)
        syncStatus.error = nil
        errorMessage = nil
    }
    @ObservationIgnored private(set) lazy var chat = AssistantModel(home: self, database: database)
    private let feedback = HomeFeedback()
    private var revision = 0
    private(set) var input: HomeInput?
    private(set) var reauthenticationRequired = false

    func resumePendingAccount(_ form: LoginForm) async throws {
        try await database.resumePendingAccount(form)
        reauthenticationRequired = false
        await refresh()
    }

    private(set) var onboarding: OnboardingModel?
    private(set) var book: HomeBook?
    private(set) var pages: LedgerPages?
    private(set) var ledgerCards: [LedgerCardData] = []
    var timeline: HomeProjection? { pages?.current.timeline }
    private(set) var query = HomeQuery()
    var stats = StatsSelection()
    var ledgerDraft = LedgerDraft()
    @ObservationIgnored private var navigationWrite: Task<Void, Never>?
    @ObservationIgnored private var newlyCreatedID: String?
    private(set) var assistant = false
    private(set) var assistantMounted = false
    private(set) var saving = false
    private(set) var undoRows: [Fields] = []
    private var undoWasBatch = false
    private(set) var undoToken: UUID?
    private(set) var jumpID: String?
    var jumpToken = UUID()
    var errorMessage: String?
    public private(set) var tab: LedgerTab = .home
    private(set) var routes = HomeRoutes()
    public var overlay: LedgerOverlay? {
        get { routes.presented }
        set {
            entryTarget = nil
            entryClipboard = nil
            entryPrefill = nil
            routes.show(newValue)
        }
    }
    private(set) var entryTarget: String?
    private(set) var entryClipboard: Data?
    private(set) var entryPrefill: EntryPrefill?
    private(set) var homeMenu: [HomeQuickAction]?
    private var pendingShortcut: ShortcutRequest?

    /// Called by the iOS host for a launch item or a running scene's quick action.
    /// An optional image is supplied by the host after paste authorization.
    @discardableResult
    public func handleShortcut(_ item: UIApplicationShortcutItem, clipboard: Data? = nil) -> Bool {
        guard let request = ShortcutRequest(item, clipboard: clipboard) else { return false }
        return receive(request)
    }

    func receive(_ request: ShortcutRequest) -> Bool {
        guard input != nil else {
            guard homeMenu == nil else { return false }
            pendingShortcut = request
            return true
        }
        return openShortcut(request)
    }

    var canOpenShortcut: Bool {
        book != nil && settings["isFirstRun"]?.flag != true && !saving && routes.entry == nil
            && preferences.job != .logout
    }

    private func openShortcut(_ request: ShortcutRequest) -> Bool {
        guard canOpenShortcut else { return false }
        beginEntry(request.type, ledgerID: request.ledgerID, clipboard: request.clipboard)
        if let name = request.prefill?.ledgerName,
            let named = input?.books.first(where: { $0["name"]?.string == name })
        {
            entryTarget = named.recordID
        }
        entryPrefill = request.prefill
        play(.success)
        return true
    }

    public func beginEntry(_ type: LedgerEntryType, ledgerID: String? = nil, clipboard: Data? = nil) {
        overlay = .add(type)
        if let ledgerID, input?.books.contains(where: { $0.recordID == ledgerID }) == true {
            entryTarget = ledgerID
        }
        entryClipboard = clipboard
    }

    func rateForEntry(_ code: String, force: Bool) async throws -> EntryRate {
        try await database.entryRate(currency: code, force: force)
    }

    struct SavedEntry {
        let id: String
        let token = UUID()
        let created = ContinuousClock.now
    }
    private(set) var savedEntry: SavedEntry?

    func saveFromEntry(_ request: EntrySave) async throws {
        guard !saving else { throw LedgerFailure.busy }
        saving = true
        defer { saving = false }
        try await database.saveEntry(request, at: Date.now.ms)
        play(.success, haptic: .success)
        let fromHome = tab == .home && !routes.searchCovered
        overlay = nil
        await refresh()
        if fromHome && tab == .home && currentLedgerID == request.fields["ledgerId"]?.string {
            savedEntry = SavedEntry(id: request.id)
        }
    }

    @ObservationIgnored private var budgetWrite: Task<Void, Never>?
    @ObservationIgnored private var historyWrite: Task<Void, Never>?
    @ObservationIgnored private var budgetSerial = 0
    @ObservationIgnored private var historySerial = 0
    private(set) var budget = LedgerBudget(nil)
    private(set) var history: [String] = []
    public var assistantKeyboardVisible = false
    public var syncStatus = LedgerSyncStatus()
    public var currentLedgerID: String? { book?.id }
    public var period: LedgerMath.Period { query.period }
    public var date: Date { query.date }
    public var showingAssistant: Bool { tab == .stats && assistant }
    var settings: Fields {
        let stored = input?.settings ?? [:]
        let pending = preferences.pendingAppearance
        return pending.isEmpty ? stored : stored.merging(pending) { _, latest in latest }
    }
    var appearance: LedgerAppearance { LedgerAppearance(settings) }
    var themeMode: String { appearance.mode.rawValue }
    var entryInput: HomeInput? {
        guard var value = input else { return nil }
        value.settings = settings
        return value
    }
    var tint: UIColor {
        let hex = preferences.pendingAppearance["customThemeColor"]?.string ?? book?.theme ?? ""
        let rgb = hex.hasPrefix("#") && hex.count == 7 ? Int(hex.dropFirst(), radix: 16) : nil
        return UIColor(rgb: rgb ?? 0x007aff)
    }

    public init(database: LedgerDatabase) { self.database = database }

    public func refresh() async {
        revision += 1
        let current = revision
        do {
            var next: HomeInput
            repeat {
                let budgetVersion = budgetSerial
                let historyVersion = historySerial
                await budgetWrite?.value
                await historyWrite?.value
                await navigationWrite?.value
                next = try await database.homeInput()
                guard current == revision else { return }
                // Preserve the order of existing ledgers when appending new books.
                if let previous = input?.books {
                    let order = Dictionary(
                        uniqueKeysWithValues: previous.enumerated().map { ($0.element.recordID, $0.offset) })
                    next.books.sort { (order[$0.recordID] ?? Int.max) < (order[$1.recordID] ?? Int.max) }
                }
                let request = displayRequest
                let prepared = try await request.load(next)
                guard current == revision else { return }
                // A book, period, or budget can change while the worker runs.
                guard budgetVersion == budgetSerial, historyVersion == historySerial,
                    request == displayRequest
                else { continue }
                ledgerCards = prepared.cards
                if let selected = prepared.selected {
                    install(selected)
                } else {
                    book = nil
                    pages = nil
                }
                break
            } while true
            if input == nil {
                assistant = next.preferences["personal-ledger-stats-mode"] == "ai"
            }
            if next.settings["isFirstRun"]?.flag == true, let scope = next.settingsScope {
                if onboarding?.scope != scope {
                    onboarding?.close()
                    onboarding = OnboardingModel(home: self, database: database, scope: scope)
                }
            } else if onboarding != nil {
                onboarding?.close()
                onboarding = nil
                tab = .home
            }
            newlyCreatedID = nil
            input = next
            budget = LedgerBudget(next.settings["budget"]?.object)
            history = next.history
            homeMenu = HomeQuickAction.menu(next)
            if let request = pendingShortcut {
                pendingShortcut = nil
                _ = openShortcut(request)
            }
        } catch is CancellationError {
            return
        } catch LedgerFailure.reauthenticationRequired {
            guard current == revision else { return }
            clearSession()
            reauthenticationRequired = true
        } catch {
            if current == revision { report(error) }
        }
    }

    private var displayRequest: LedgerDisplayRequest {
        LedgerDisplayRequest(
            ledgerID: newlyCreatedID ?? book?.id, query: query, preferred: book?.preferredPeriod,
            followsBudget: tab != .stats || assistant)
    }

    private func install(_ selected: (HomeBook, LedgerPages)) {
        let (next, prepared) = selected
        if book?.id != next.id { stats.detail = nil }
        book = next
        pages = prepared
        query = prepared.current.query
    }

    func stepPeriod(_ step: Int) {
        guard step == 1 || step == -1 else { return }
        changeQuery { $0.move(step) }
        play(.tick, haptic: .light)
    }

    func refreshTimeZone() {
        if pages?.current.zone != .current { changeQuery { _ in } }
    }

    func changeQuery(_ change: (inout HomeQuery) -> Void) {
        guard let book else { return }
        var next = query
        change(&next)
        guard next != query || pages?.current.zone != .current else { return }
        do {
            pages = try LedgerPages(book: book, query: next, previous: pages)
            query = next
        } catch { report(error) }
    }

    public func setPeriod(_ period: LedgerMath.Period, date: Date) {
        changeQuery {
            $0.period = period
            $0.date = date
        }
    }

    private func remember(_ choice: LedgerDatabase.NavigationPreference) {
        let preceding = navigationWrite
        navigationWrite = Task {
            await preceding?.value
            do { try await database.remember(choice) } catch { report(error) }
        }
    }

    func addLedger() async {
        let draft = ledgerDraft
        guard draft.canAdd, !saving else { return }
        saving = true
        defer { saving = false }
        await navigationWrite?.value
        do {
            newlyCreatedID = try await database.createLedger(
                name: draft.trimmed, kind: draft.kind, currency: draft.currency, at: Date.now.ms)
            ledgerDraft = LedgerDraft()
            play(.success, haptic: .success)
            await refresh()
        } catch { report(error) }
    }

    func removalRequest(for ledger: Fields) -> LedgerRemoval? {
        guard let input, input.books.count > 1 else {
            errorMessage = "至少保留一个账本"
            return nil
        }
        guard !saving, ledger.recordID != currentLedgerID, input.books.contains(ledger) else { return nil }
        return LedgerRemoval(ledger: ledger, transactions: input.rows)
    }

    func changeCategories(_ action: CategoryChange, in snapshot: CategoryCatalog) async throws -> CategoryResult {
        guard !saving else { throw LedgerFailure.busy }
        saving = true
        defer { saving = false }
        await navigationWrite?.value
        guard currentLedgerID == snapshot.id, tab == .settings, settingsDestination == .categories else {
            throw CategoryIssue.changed
        }
        let result = try await database.changeCategories(action, in: snapshot, at: Date.now.ms)
        if result.removed > 0, let token = undoToken { expireUndo(token) }
        switch action {
        case .move: play(.tick, haptic: .light)
        case .remove, .removeGroups: play(.delete, haptic: .medium)
        case .transfer, .group: play(.success, haptic: .success)
        case .save(let draft) where draft.id == nil: play(.success, haptic: .success)
        default: break
        }
        await refresh()
        return result
    }

    func changeShortcuts(_ change: ShortcutChange, expected: [LedgerShortcut]) async throws {
        guard !saving, tab == .settings, settingsDestination == .shortcuts else { throw ShortcutIssue.changed }
        saving = true
        defer { saving = false }
        try await database.changeShortcuts(change, expected: expected, at: Date.now.ms)
        switch change {
        case .save: play(.success, haptic: .light)
        case .move: play(.tick, haptic: .light)
        case .delete: play(.delete, haptic: .medium)
        }
        await refresh()
    }

    func changeAutoRecords(_ action: AutoRecordChange) async throws {
        guard !saving, tab == .settings, settingsDestination == .autoRecords else { throw AutoRecordIssue.changed }
        saving = true
        defer { saving = false }
        let changed = try await database.changeAutoRecords(action, at: Date.now.ms)
        if changed {
            switch action {
            case .save: play(.success, haptic: .light)
            case .toggle, .all: play(.tick, haptic: .light)
            case .delete: play(.delete, haptic: .medium)
            }
        }
        await refresh()
    }

    func saveSettingsLedger(_ form: LedgerEditor) async throws {
        guard !saving else { throw LedgerFailure.busy }
        saving = true
        defer { saving = false }
        await navigationWrite?.value
        let id = try await database.saveLedgerFromSettings(form, at: Date.now.ms)
        if form.original == nil { newlyCreatedID = id }
        play(.success, haptic: .success)
        await refresh()
    }

    func removeLedger(_ removal: LedgerRemoval, fromSettings: Bool = false) async {
        guard !saving, let current = currentLedgerID, fromSettings || current != removal.id else { return }
        saving = true
        defer { saving = false }
        await navigationWrite?.value
        do {
            if fromSettings {
                guard let next = input?.books.first(where: { $0.recordID != removal.id }) else {
                    throw LedgerManagementError.lastLedger
                }
                try await database.deleteLedgerFromSettings(
                    removal, currentID: current, firstRemainingID: next.recordID, at: Date.now.ms)
            } else {
                try await database.deleteInactiveLedger(removal, currentID: current, at: Date.now.ms)
            }
            if undoRows.contains(where: { $0["ledgerId"] == .string(removal.id) }) {
                undoRows = []
                undoToken = nil
            }
            play(.delete, haptic: fromSettings ? .medium : nil)
            await refresh()
        } catch LedgerManagementError.lastLedger {
            errorMessage = "至少保留一个账本"
            await refresh()
        } catch LedgerFailure.sourceChanged {
            errorMessage = "账本或流水已变更，请重新核对后再删除。"
            await refresh()
        } catch { report(error) }
    }

    @discardableResult public func switchBook(_ id: String) -> Bool {
        guard let input, let target = input.books.first(where: { $0.recordID == id }) else { return false }
        do {
            install(try displayRequest.prepare(target, in: input))
            remember(.ledger(id))
            return true
        } catch {
            report(error)
            return false
        }
    }

    public func select(_ next: LedgerTab) {
        guard next != tab else { return }
        play(.click, haptic: .light)
        if tab == .settings, preferences.destination != nil { preferences.navigate(nil) }
        if tab == .ledgers, ledgerDraft != LedgerDraft() { ledgerDraft = LedgerDraft() }
        if tab == .stats {
            if assistantKeyboardVisible { assistantKeyboardVisible = false }
            if stats != StatsSelection() { stats = StatsSelection() }
        }
        if next == .stats && assistant && !assistantMounted { assistantMounted = true }
        if next == .home, let prepared = pages, prepared.current !== prepared.home {
            pages?.returnHome()
            query = prepared.home.query
        }
        tab = next
    }

    func selectAssistant(_ enabled: Bool) {
        if tab == .settings { preferences.navigate(nil) }
        if !enabled && assistantMounted { chat.close() }
        ledgerDraft = LedgerDraft()
        if enabled { stats = StatsSelection() }
        assistant = enabled
        assistantMounted = enabled
        assistantKeyboardVisible = false
        remember(.assistant(enabled))
        tab = .stats
    }

    public func openTransactionOnHome(_ row: Fields) {
        guard let id = row["ledgerId"]?.string, let ms = row["date"]?.millis, switchBook(id) else { return }
        routes = HomeRoutes()
        if tab == .stats && !assistant {
            play(.success, haptic: .medium)
            stats = StatsSelection()
            tab = .home
            changeQuery {
                $0 = HomeQuery(date: Date(ms: ms), period: book?.preferredPeriod ?? $0.period)
            }
        } else {
            select(.home)
            changeQuery {
                $0.date = Date(ms: ms)
                $0.type = nil
            }
        }
        jumpID = row.recordID
        jumpToken = UUID()
    }

    func consumeJump() -> String? {
        defer { jumpID = nil }
        return jumpID
    }

    func play(_ sound: HomeFeedback.Sound, haptic: HomeFeedback.Haptic? = nil) {
        feedback.play(sound, haptic: haptic, settings: settings)
    }

    func expireUndo(_ token: UUID) {
        guard token == undoToken else { return }
        undoToken = nil
        undoRows = []
    }

    func update(_ originals: [Fields], changes: Fields, batch: Bool = false) async -> Bool {
        guard !saving, !originals.isEmpty, !changes.isEmpty else { return false }
        saving = true
        defer { saving = false }
        do {
            let restoringBatch = changes["isDeleted"] == .bool(false) && undoWasBatch && originals == undoRows
            let updated = try await database.updateExistingTransactions(
                originals, changes: changes, at: Date.now.ms, batch: batch || restoringBatch)
            switch changes["isDeleted"] {
            case .bool(true):
                undoRows = updated
                undoWasBatch = batch || updated.count > 1
                undoToken = UUID()
                play(.delete, haptic: .light)
            case .bool(false):
                undoRows = []
                undoToken = nil
                play(.undo)
            default:
                play(.success, haptic: .success)
            }
            await refresh()
            return true
        } catch {
            report(error)
            if error as? LedgerFailure == .sourceChanged { await refresh() }
            return false
        }
    }

    // Controls update immediately. Serialize actor calls so a slow write cannot
    // overwrite a later keystroke, a clear, or an edit made just before dismissal.
    func changeBudget(_ edit: LedgerBudget.Edit) {
        var next = budget
        do { try next.apply(edit) } catch {
            report(error)
            return
        }
        guard next != budget else { return }
        acceptBudget(next)
        budgetSerial += 1
        let serial = budgetSerial
        let previous = budgetWrite
        budgetWrite = Task {
            await previous?.value
            do {
                let stored = try await database.updateBudget(edit, at: Date.now.ms)
                if serial == budgetSerial {
                    if stored != budget { acceptBudget(stored) }
                    let queue = try await database.rows(.syncQueue)
                    if serial == budgetSerial {
                        input?.queued = queue.count
                        input?.pendingRevision = queue.compactMap { $0["updatedAt"]?.millis }.max()
                    }
                }
            } catch {
                report(error)
                if serial == budgetSerial, let stored = try? await database.localSettings() {
                    if serial == budgetSerial { acceptBudget(LedgerBudget(stored["budget"]?.object)) }
                }
            }
        }
    }

    private func acceptBudget(_ value: LedgerBudget) {
        let old = book?.preferredPeriod
        budget = value
        input?.settings["budget"] = .object(value.fields)
        guard book?.trading == false else { return }
        book?.budget = value.enabled ? value.fields : nil
        var updated = query
        if value.enabled && old != value.display { updated.period = value.display }
        guard let book else { return }
        do {
            pages = try LedgerPages(book: book, query: updated)
            query = updated
        } catch { report(error) }
    }

    func rememberSearch(_ term: String?) {
        if let term {
            let text = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, history.first != text else { return }
            history = [text] + Array(history.filter { $0 != text }.prefix(9))
        } else {
            history = []
        }
        historySerial += 1
        let serial = historySerial
        let previous = historyWrite
        historyWrite = Task {
            await previous?.value
            do {
                let saved = try await database.updateSearchHistory(term)
                if serial == historySerial { history = saved }
            } catch {
                errorMessage = "搜索历史保存失败，请检查本机存储空间。"
                if let stored = try? await database.localSettings(), serial == historySerial {
                    history = stored["searchHistory"]?.array?.compactMap(\.string) ?? []
                }
            }
        }
    }

    func attachment(_ key: String) async throws -> Data? {
        try await database.attachment(key: key)
    }

    private func report(_ error: Error) {
        switch error as? LedgerFailure {
        case .sourceChanged: errorMessage = "账目已变更，请重新选择。"
        case .incompleteInventory: errorMessage = "操作会影响已分配的买入记录，请先检查相关卖出记录。"
        case .invalidRecord: errorMessage = "请检查账本、分类和账目类型是否一致。"
        default: errorMessage = "本机账本读写失败，请重试。"
        }
    }
}
