import Foundation
import LedgerCore
import Observation
import SwiftUI

@MainActor @Observable final class CategorySettingsModel {
    enum Panel: Equatable {
        case category, group
        case transfer(String)
        case removeAll
    }
    struct Confirmation: Identifiable {
        let id = UUID()
        let message: String
        let action: CategoryChange
    }
    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private let database: LedgerDatabase
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var closed = false
    private(set) var catalog: CategoryCatalog?
    private(set) var busy = false
    private(set) var loadFailed = false
    private(set) var panel: Panel?
    var confirmation: Confirmation?
    var type = "expense"
    var sorting = true
    var onlyUngrouped = false
    var category = CategoryDraft(type: "expense")
    var group = CategoryGroupDraft()
    var groupType = "expense"
    var target = ""
    var message: String?

    init(home: LedgerHomeModel, database: LedgerDatabase) {
        self.home = home
        self.database = database
    }
    func load() async {
        guard !closed, !busy, let home,
            let book = home.input?.books.first(where: { $0.recordID == home.currentLedgerID })
        else { return }
        revision += 1
        let token = revision
        do {
            let data = try await database.categoryCatalog(for: book)
            guard token == revision, !closed, !Task.isCancelled, home.currentLedgerID == data.id else { return }
            if catalog?.id != data.id || catalog?.trading != data.trading {
                type = data.trading ? "trade" : "expense"
                sorting = true
                onlyUngrouped = false
            }
            if let previous = catalog, previous != data {
                if panel != nil || confirmation != nil {
                    dismiss()
                    home.errorMessage = CategoryIssue.changed.errorDescription
                }
                confirmation = nil
            }
            catalog = data
            loadFailed = false
        } catch {
            guard token == revision, !closed, !Task.isCancelled else { return }
            dismiss()
            confirmation = nil
            catalog = nil
            loadFailed = true
        }
    }

    func openCategory(_ row: Fields? = nil) {
        guard !busy, !closed else { return }
        category = CategoryDraft(type: type, original: row)
        present(.category)
    }
    func openGroup(_ row: Fields? = nil) {
        guard let catalog, !catalog.trading, !busy, !closed else { return }
        let items = row.flatMap { catalog.members[$0.recordID] } ?? []
        group = CategoryGroupDraft(id: row?.recordID, name: row?["name"]?.string ?? "", members: items)
        let selected = catalog.items.filter { items.contains($0.recordID) }
        let income = selected.contains { $0["type"] == .string("income") }
        let expense = selected.contains { $0["type"] == .string("expense") }
        groupType = income && !expense ? "income" : "expense"
        present(.group)
    }

    func toggle(_ key: String) {
        guard !busy else { return }
        if let owner = catalog?.owners[key], owner != group.id { return }
        if let index = group.members.firstIndex(of: key) {
            group.members.remove(at: index)
        } else {
            group.members.append(key)
        }
    }
    func ask(_ action: CategoryChange) {
        guard let catalog, !closed, !busy else { return }
        let prompt: String
        switch action {
        case .initialize: prompt = "确定要为当前账本初始化默认分类吗？"
        case .clean: prompt = "确定要清理当前账本的重复分类（含未归类）吗？这将合并同名分类并更新相关账单。"
        case .removeGroups: prompt = "确定删除该分类组吗？"
        case .remove(let key):
            guard let item = catalog.items.first(where: { $0.recordID == key }) else { return }
            if catalog.requiresTransfer(key) {
                target = ""
                present(.transfer(key))
                return
            }
            prompt = "确定删除“\(item["name"]?.string ?? "")”分类吗？\n当前有 0 个账目使用该分类。"
        default: return
        }
        confirmation = Confirmation(message: prompt, action: action)
    }
    func present(_ next: Panel) {
        guard !busy, !closed else { return }
        message = nil
        panel = next
    }
    func dismiss() {
        guard !busy else { return }
        panel = nil
        message = nil
        target = ""
    }
    func submit(_ action: CategoryChange) {
        guard let home, let snapshot = catalog, !closed, !busy else { return }
        busy = true
        revision += 1
        message = nil
        Task {
            do {
                let result = try await home.changeCategories(action, in: snapshot)
                busy = false
                guard !closed else { return }
                dismiss()
                await load()
                guard !closed else { return }
                switch action {
                case .initialize:
                    if home.input?.loggedIn == true && !home.preferences.busy && home.syncStatus.online {
                        home.preferences.start(.sync)
                    } else {
                        home.errorMessage = "初始化完成，默认分类已保存在本机。"
                    }
                case .clean:
                    var text = "清理完成：合并了 \(result.removed) 个重复分类，更新了 \(result.moved) 条账单。"
                    if result.protectedDuplicates > 0 {
                        text += "已跳过其他账本引用或物品类型不同的分类。"
                    }
                    home.errorMessage = text
                default: break
                }
            } catch {
                busy = false
                guard !closed else { return }
                if error as? CategoryIssue == .changed || error as? LedgerFailure == .sourceChanged {
                    dismiss()
                    await home.refresh()
                    await load()
                    home.errorMessage = CategoryIssue.changed.errorDescription
                    return
                }
                let text =
                    (error as? CategoryIssue)?.errorDescription
                    ?? (error as? LedgerFailure == .incompleteInventory
                        ? "买卖批次或库存不完整，未转移任何账目。" : "保存失败，请重试")
                if panel != nil { message = text } else { home.errorMessage = text }
            }
        }
    }

    func close() {
        closed = true
        revision += 1
        panel = nil
        confirmation = nil
        catalog = nil
    }
}
