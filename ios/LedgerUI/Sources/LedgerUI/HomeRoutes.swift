import LedgerCore

/// The 7.7.1 search view stays mounted while its row editor or viewer covers it.
/// Keeping the same view identity also preserves scroll position, query and filters.
struct HomeRoutes {
    private(set) var presented: LedgerOverlay?
    private(set) var searchCovered = false

    // Only a change of surface should animate. A draft, date or image change
    // inside the current presentation must not restart its transition.
    enum Surface: Equatable { case search, budget, images, entry, syncLog }
    var surface: Surface? {
        switch presented {
        case .search: .search
        case .budget: .budget
        case .images: .images
        case .add, .edit: .entry
        case .syncLog: .syncLog
        case nil: nil
        }
    }

    var searchVisible: Bool {
        if case .search = presented { return true }
        return searchCovered
    }

    var entry: (type: LedgerEntryType, original: Fields?)? {
        switch presented {
        case .add(let type): return (type, nil)
        case .edit(let row): return (row["type"] == .string("income") ? .income : .expense, row)
        default: return nil
        }
    }

    var viewingImages: Bool {
        if case .images = presented { return true }
        return false
    }

    var hidesBar: Bool {
        switch presented {
        case .add, .budget, .search: return true
        default: return searchCovered
        }
    }

    mutating func show(_ next: LedgerOverlay?) {
        switch next {
        case .edit, .images:
            searchCovered = searchVisible
            presented = next
        case nil where searchCovered:
            searchCovered = false
            presented = .search
        default:
            searchCovered = false
            presented = next
        }
    }
}
