import LedgerCore
import UIKit

/// Matches the items already installed by HomeQuickActionsPlugin in 7.7.1.
struct HomeQuickAction: Equatable {
    static let prefix = "home_quick_action:"
    let id: String
    let title: String
    let ledgerID: String
    let type: String

    static func menu(_ input: HomeInput) -> [Self] {
        guard input.settings["isFirstRun"]?.flag != true else { return [] }
        let live = Set(input.books.filter(\.isLive).map(\.recordID))
        var seen = Set<String>()
        return input.shortcuts.prefix(LedgerShortcut.limit).compactMap { action in
            guard live.contains(action.ledgerID), seen.insert(action.id).inserted else { return nil }
            return Self(
                id: action.id, title: action.title.isEmpty ? "记一笔" : action.title,
                ledgerID: action.ledgerID, type: action.type)
        }
    }

    @MainActor var item: UIApplicationShortcutItem {
        let shortcut = UIMutableApplicationShortcutItem(type: Self.prefix + id, localizedTitle: title)
        shortcut.icon = UIApplicationShortcutIcon(
            systemImageName: type == "income" ? "arrow.down.circle" : "arrow.up.circle")
        shortcut.userInfo = ["id": id as NSString, "ledgerId": ledgerID as NSString, "type": type as NSString]
        return shortcut
    }
}

struct ShortcutRequest {
    let ledgerID: String?
    let type: LedgerEntryType
    var clipboard: Data?
    var prefill: EntryPrefill?

    @MainActor init?(_ item: UIApplicationShortcutItem, clipboard: Data?) {
        self.clipboard = clipboard
        if item.type == "add_transaction" {
            ledgerID = nil
            type = .expense
            return
        }
        guard item.type.hasPrefix(HomeQuickAction.prefix), let info = item.userInfo,
            let ledger = info["ledgerId"] as? String, !ledger.isEmpty,
            let raw = info["type"] as? String, let action = LedgerEntryType(rawValue: raw)
        else { return nil }
        ledgerID = ledger
        type = action
    }
}
