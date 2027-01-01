import LedgerCore
import SwiftUI

@MainActor @Observable final class ShortcutModel {
    struct Removal: Identifiable {
        let id: String
        let expected: [LedgerShortcut]
    }

    private weak var home: LedgerHomeModel?
    private var expected: [LedgerShortcut] = []
    private(set) var editingID: String?
    private(set) var ledgerID = ""
    private(set) var type = "expense"
    private(set) var presenting = false
    private(set) var busy = false
    var title = ""
    var deleting: Removal?

    init(home: LedgerHomeModel) { self.home = home }

    var actions: [LedgerShortcut] { home?.input?.shortcuts ?? [] }
    var books: [Fields] { home?.input?.books ?? [] }
    var canCreate: Bool { actions.count < LedgerShortcut.limit }
    var disabled: Bool { busy || home?.saving != false }
    var ledger: Fields? { book(ledgerID) }
    func book(_ id: String) -> Fields? { books.first { $0.recordID == id } }
    private var automatic: String { LedgerShortcut.defaultTitle(ledger, type: type) }
    private var animation: Animation? {
        home?.settings["enableAnimations"]?.flag == true ? .easeOut(duration: 0.2) : nil
    }

    func open(_ item: LedgerShortcut? = nil) {
        guard let home, !disabled else { return }
        if let item {
            ledgerID = item.ledgerID
        } else {
            guard canCreate else {
                home.errorMessage = ShortcutIssue.limit.errorDescription
                return
            }
            guard let current = book(home.currentLedgerID ?? "") ?? books.first else {
                home.errorMessage = "请先创建账本"
                return
            }
            ledgerID = current.recordID
        }
        expected = actions
        editingID = item?.id
        type = item?.type ?? "expense"
        title = item?.title ?? ""
        if title.isEmpty { title = automatic }
        withAnimation(animation) { presenting = true }
    }

    func select(ledgerID: String? = nil, type: String? = nil) {
        let replace = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title == automatic
        if let ledgerID { self.ledgerID = ledgerID }
        if let type { self.type = type }
        if replace { title = automatic }
    }

    func dismiss() {
        guard !busy else { return }
        withAnimation(animation) { presenting = false }
        expected = []
    }

    func save() async {
        guard presenting else { return }
        await apply(.save(id: editingID, title: title, ledgerID: ledgerID, type: type), expected: expected)
    }

    func move(_ item: LedgerShortcut, delta: Int) {
        let snapshot = actions
        guard snapshot.contains(item) else { return }
        Task { await apply(.move(id: item.id, delta: delta), expected: snapshot) }
    }

    func apply(_ change: ShortcutChange, expected: [LedgerShortcut]) async {
        guard let home, !disabled else { return }
        busy = true
        defer { busy = false }
        do {
            try await home.changeShortcuts(change, expected: expected)
            if case .save = change { withAnimation(animation) { presenting = false } }
        } catch {
            guard self.home != nil else { return }
            let issue = error as? ShortcutIssue
            if issue == .changed || issue == .book { await home.refresh() }
            if issue == .changed { presenting = false }
            self.home?.errorMessage = issue?.errorDescription ?? "快捷方式保存失败，请重试。"
        }
    }

    func close() {
        home = nil
        deleting = nil
        presenting = false
        expected = []
    }
}
