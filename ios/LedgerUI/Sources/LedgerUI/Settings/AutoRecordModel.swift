import Foundation
import LedgerCore
import Observation
import SwiftUI

struct AutoRecordList {
    struct Row: Identifiable {
        let rule: AutoRecordRule
        let subtitle: String
        let invalid: Bool
        var id: String { rule.id }
    }
    let rows: [Row]
    let enabled: Int
    let expense: Decimal
    let income: Decimal

    init(_ input: HomeInput?) {
        let rules = input?.automaticRules ?? []
        let ledgers = Dictionary(
            (input?.books ?? []).filter(\.isLive).map { ($0.recordID, $0) },
            uniquingKeysWith: { first, _ in first })
        let categories = Dictionary(
            (input?.categories ?? []).filter(\.isLive).map { ($0.recordID, $0) },
            uniquingKeysWith: { first, _ in first })
        rows = rules.map { rule in
            let ledger = ledgers[rule.ledgerID]
            let category = categories[rule.categoryID]
            let type = rule.type == "income" ? "收入" : "支出"
            let invalid = ledger == nil || category == nil || ledger?["ledgerType"] == .string("trading")
            let bookName = ledger?["name"]?.string ?? "账本已删除"
            let categoryName = category?["name"]?.string ?? "分类已删除"
            return Row(rule: rule, subtitle: "\(bookName) · \(type) · \(categoryName)", invalid: invalid)
        }
        // The summary is the nominal amount per rule, regardless of frequency or switch.
        enabled = rules.filter(\.enabled).count
        expense = rules.filter { $0.type == "expense" }.reduce(Decimal.zero) { $0 + $1.amount }
        income = rules.filter { $0.type == "income" }.reduce(Decimal.zero) { $0 + $1.amount }
    }
}

@MainActor @Observable final class AutoRecordModel {
    enum Step: Hashable { case basic, rule }
    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private var closed = false
    private(set) var busy = false
    private(set) var presenting = false
    private(set) var step = Step.basic
    var draft = AutoRecordDraft()
    var deleting: AutoRecordRule?
    var bulkMenu = false

    init(home: LedgerHomeModel) { self.home = home }
    var list: AutoRecordList { AutoRecordList(home?.input) }
    var books: [Fields] {
        home?.input?.books.filter { $0.isLive && $0["ledgerType"] != .string("trading") } ?? []
    }
    var categories: [Fields] {
        home?.input?.categories.filter {
            $0.isLive && $0["ledgerId"] == .string(draft.ledgerID) && $0["type"] == .string(draft.type)
        } ?? []
    }
    var disabled: Bool { busy || home?.saving == true }
    private var animation: Animation? {
        home?.settings["enableAnimations"]?.flag == true ? .easeOut(duration: 0.2) : nil
    }

    func open(_ rule: AutoRecordRule? = nil, at date: Date = .now) {
        guard !closed, !disabled, let home else { return }
        bulkMenu = false
        draft = AutoRecordDraft(rule, at: date)
        if rule == nil {
            guard let ledger = books.first(where: { $0.recordID == home.currentLedgerID }) ?? books.first else {
                home.errorMessage = "请先创建普通记账本"
                return
            }
            selectLedger(ledger.recordID)
        }
        step = .basic
        withAnimation(animation) { presenting = true }
    }

    func selectLedger(_ key: String) {
        draft.ledgerID = key
        draft.categoryID = categories.first?.recordID ?? ""
    }
    func selectType(_ type: String) {
        draft.type = type
        draft.categoryID = categories.first?.recordID ?? ""
    }
    func next() {
        let text = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            home?.errorMessage = AutoRecordIssue.name.errorDescription
            return
        }
        guard books.contains(where: { $0.recordID == draft.ledgerID }) else {
            home?.errorMessage = AutoRecordIssue.book.errorDescription
            return
        }
        draft.name = text
        if !categories.contains(where: { $0.recordID == draft.categoryID }) {
            draft.categoryID = categories.first?.recordID ?? ""
        }
        step = .rule
    }
    func back() { step = .basic }
    func dismiss() {
        guard !busy else { return }
        withAnimation(animation) { presenting = false }
    }

    func apply(_ change: AutoRecordChange) async {
        guard let home, !closed, !disabled else { return }
        bulkMenu = false
        busy = true
        do {
            try await home.changeAutoRecords(change)
            busy = false
            if case .save = change { dismiss() }
        } catch {
            busy = false
            guard !closed else { return }
            let issue = error as? AutoRecordIssue
            if issue == .changed || issue == .category || issue == .book {
                await home.refresh()
                if issue == .changed { dismiss() }
            }
            guard !closed else { return }
            home.errorMessage = issue?.errorDescription ?? "自动记录保存失败，请重试。"
        }
    }

    func submit(_ change: AutoRecordChange) {
        Task { await apply(change) }
    }
    func close() {
        closed = true
        bulkMenu = false
        presenting = false
        deleting = nil
    }
}
