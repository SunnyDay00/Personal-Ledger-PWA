import Foundation
import LedgerCore

/// Full-period totals and the visible rows have different lifetimes. Filters
/// and sorting only change the rows. Never share a report between data loads.
final class PeriodPage: Sendable {
    let query: HomeQuery
    let timeline: HomeProjection
    let report: StatsProjection
    let zone: TimeZone

    init(book: HomeBook, query: HomeQuery, zone: TimeZone, previous: PeriodPage? = nil) throws {
        let timeline = try HomeProjection(book: book, query: query, zone: zone)
        self.query = query
        self.timeline = timeline
        self.zone = zone
        if let previous, previous.zone == zone, previous.query.period == query.period,
            previous.timeline.interval == timeline.interval
        {
            report = previous.report
        } else {
            report = StatsProjection(book: book, timeline: timeline, period: query.period, zone: zone)
        }
    }
}

/// At most two pages for the active book. Usually both references are identical.
/// The second preserves the existing filter reset and preferred budget period
/// rules without sorting transactions during the return animation.
struct LedgerPages: Sendable {
    private(set) var current: PeriodPage
    let home: PeriodPage

    init(book: HomeBook, query: HomeQuery, zone: TimeZone = .current, previous: LedgerPages? = nil) throws {
        let standard = HomeQuery(date: query.date, period: book.preferredPeriod ?? query.period)
        let normal: PeriodPage
        if let cached = previous?.home, cached.query == standard, cached.zone == zone {
            normal = cached
        } else {
            normal = try PeriodPage(book: book, query: standard, zone: zone, previous: previous?.home)
        }
        home = normal
        if query == standard {
            current = normal
        } else {
            current = try PeriodPage(
                book: book, query: query, zone: zone,
                previous: query.period == standard.period ? normal : previous?.current)
        }
    }

    mutating func returnHome() { current = home }
}

/// Capture only the inputs that can affect a refresh while it is off the main actor.
struct LedgerDisplayRequest: Equatable, Sendable {
    let ledgerID: String?
    let query: HomeQuery
    let preferred: Period?
    let followsBudget: Bool

    func prepare(_ target: Fields, in data: HomeInput) throws -> (HomeBook, LedgerPages) {
        let next = try HomeBook(target, in: data)
        var request = query
        if followsBudget, let period = next.preferredPeriod, preferred != period {
            request.period = period
        }
        return (next, try LedgerPages(book: next, query: request))
    }

    func load(_ data: HomeInput) async throws -> (cards: [LedgerCardData], selected: (HomeBook, LedgerPages)?) {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let cards = LedgerCardData.list(data)
            try Task.checkCancellation()
            let target = data.books.first { $0.recordID == self.ledgerID } ?? data.selectedBook
            let selected = try target.map { try self.prepare($0, in: data) }
            return (cards, selected)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
