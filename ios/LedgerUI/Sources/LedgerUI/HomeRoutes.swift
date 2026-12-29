import LedgerCore

/// The 7.7.1 search view stays mounted while its row editor or viewer covers it.
/// Keeping the same view identity also preserves scroll position, query and filters.
struct HomeRoutes {
    private(set) var presented: LedgerOverlay?
    private(set) var searchCovered = false

    var searchVisible: Bool {
        if case .search = presented { return true }
        return searchCovered
    }

    var hostOverlay: LedgerOverlay? {
        switch presented {
        case .edit, .add, .syncLog: return presented
        case .budget, .search, .images, nil: return nil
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
