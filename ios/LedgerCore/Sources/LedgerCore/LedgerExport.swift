import Foundation

public enum LedgerFileError: Error, LocalizedError {
    case noRecords, invalidDate, invalidFile, duplicateID, missingLot, incompatibleCategory
    public var errorDescription: String? {
        switch self {
        case .noRecords: "暂无可导出的记录"
        case .invalidDate: "请检查导出日期"
        case .invalidFile: "没有可导入的记录，请检查 CSV 文件的格式、金额和日期。"
        case .duplicateID: "CSV 内有重复的流水 ID，请检查文件后重试。"
        case .missingLot: "卖出记录引用的买入批次不存在，请检查 CSV 中的批次关系。"
        case .incompatibleCategory: "同名类目的卡密类型不一致，请核对后再导入。"
        }
    }
}

public struct LedgerExport: Sendable {
    public let filename: String
    public let data: Data
    public let count: Int

    // The original date input parses ISO dates as UTC, then applies setHours
    // in device time. Use the next local midnight, including across DST changes.
    static func bounds(start: String, end: String, zone: TimeZone) throws -> Range<Int64> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        func boundary(_ day: String, upper: Bool) throws -> Int64 {
            if day.isEmpty { return upper ? Int64.max : Int64.min }
            guard let date = formatter.date(from: day), formatter.string(from: date) == day,
                let span = calendar.dateInterval(of: .day, for: date)
            else { throw LedgerFileError.invalidDate }
            return Int64(((upper ? span.end : span.start).timeIntervalSince1970 * 1000).rounded())
        }
        let lower = try boundary(start, upper: false)
        let upper = try boundary(end, upper: true)
        guard lower < upper else { throw LedgerFileError.noRecords }
        return lower..<upper
    }

    static func filename(_ name: String, at time: Int64, zone: TimeZone, suffix: String = "csv") -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let base = name.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var safe = ""
        for c in base {
            guard safe.utf8.count + String(c).utf8.count <= 220 else { break }
            safe.append(c)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyyMMdd_HHmm"
        let stamp = formatter.string(from: Date(timeIntervalSince1970: Double(time) / 1000))
        return (safe.isEmpty ? "export" : safe) + "_" + stamp + "." + suffix
    }
}

extension LedgerDatabase {
    func checkedBook(_ expected: Fields, dataset: String) throws -> String {
        let id = try expected.required("id")
        guard !expected.deleted, let row = try storage.records(dataset, .ledgers, id: id).first,
            CloudFormat.local(row.value, table: .ledgers) == expected
        else { throw LedgerFailure.sourceChanged }
        return id
    }

    /// Unlike WebDAV, the selected ledger export never includes tombstones.
    public func exportLedgerCSV(
        _ ledger: Fields, start: String, end: String, at time: Int64, zone: TimeZone = .current
    ) throws -> LedgerExport {
        let id = try checkedBook(ledger, dataset: activeID())
        let span = try LedgerExport.bounds(start: start, end: end, zone: zone)
        let records = try rows(.transactions).filter { row in
            guard !row.deleted, row.text("ledgerId") == id, let stamp = row["date"]?.millis else { return false }
            return span.contains(stamp)
        }.sorted {
            let a = $0["date"]?.millis ?? 0
            let b = $1["date"]?.millis ?? 0
            return a == b ? $0.text("id") > $1.text("id") : a > b
        }
        guard !records.isEmpty else { throw LedgerFileError.noRecords }
        let live = try rows(.categories).filter { !$0.deleted && $0.text("ledgerId") == id }
        let categories = Dictionary(live.map { ($0.text("id"), $0) }, uniquingKeysWith: { first, _ in first })
        let bytes = try BackupCSV.encode(records, categories: categories, books: [id: ledger])
        try Task.checkCancellation()
        try apply(
            [
                LocalEdit(
                    .settings, id: "main",
                    changes: ["exportStartDate": .string(start), "exportEndDate": .string(end)])
            ], at: time)
        return LedgerExport(
            filename: LedgerExport.filename(ledger.text("name"), at: time, zone: zone), data: bytes,
            count: records.count)
    }
}
