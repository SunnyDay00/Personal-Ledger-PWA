import Foundation
import LedgerCore
import Observation
import SwiftUI

/// Only the copy created for the share sheet is removed. The URL returned by
/// the document picker is always read-only and never owned by the app.
final class LedgerShareFile: Identifiable, Sendable {
    /// Sweep our own abandoned copies once, never while a share is in progress.
    private static let shareRoot: URL = {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("PersonalLedgerShares", isDirectory: true)
        if let previous = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for item in previous where UUID(uuidString: item.lastPathComponent) != nil {
                try? manager.removeItem(at: item)
            }
        }
        return root
    }()

    static func cleanPreviousSession() async { _ = shareRoot }

    let id: UUID
    let url: URL
    private let folder: URL
    private init(_ export: LedgerExport) throws {
        let id = UUID()
        self.id = id
        let directory = Self.shareRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let file = directory.appendingPathComponent(export.filename, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do { try export.data.write(to: file, options: [.atomic, .completeFileProtection]) } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        folder = directory
        url = file
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    static func prepare(_ export: LedgerExport) async throws -> LedgerShareFile {
        try Task.checkCancellation()
        return try LedgerShareFile(export)
    }

    static func read(_ url: URL) async throws -> Data {
        guard url.isFileURL, url.pathExtension.lowercased() == "csv" else { throw LedgerFileError.invalidFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        return try Data(contentsOf: url)
    }
}

@MainActor @Observable final class BookSettingsModel {
    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private let database: LedgerDatabase
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var transfer: Task<Void, Never>?
    private(set) var busy = false
    var start: SearchDay?
    var end: SearchDay?
    var form = LedgerEditor()
    var presenting = false
    var removal: LedgerRemoval?
    var importing = false
    var share: LedgerShareFile?
    private var target: Fields?

    init(home: LedgerHomeModel, database: LedgerDatabase) {
        self.home = home
        self.database = database
        start = Self.day(home.settings["exportStartDate"]?.string)
        end = Self.day(home.settings["exportEndDate"]?.string)
    }
    static func day(_ value: String?) -> SearchDay? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return SearchDay(date, zone: .gmt)
    }
    var locked: Bool {
        guard let ledger = form.original else { return false }
        return home?.input?.rows.contains(where: { $0.isLive && $0["ledgerId"] == ledger["id"] }) == true
    }
    private var animation: Animation? {
        home?.settings["enableAnimations"]?.flag == true ? .easeOut(duration: 0.22) : nil
    }

    func open(_ book: Fields?) {
        guard !busy, !closed else { return }
        form = LedgerEditor(book)
        withAnimation(animation) { presenting = true }
    }
    func cancel() {
        withAnimation(animation) { presenting = false }
    }
    func save() async {
        guard let home, !busy, !closed, presenting else { return }
        busy = true
        defer { busy = false }
        do {
            try await home.saveSettingsLedger(form)
            cancel()
        } catch LedgerManagementError.invalidName {
            home.errorMessage = "请输入账本名称"
        } catch LedgerManagementError.lockedType {
            home.errorMessage = "已有记录后不能修改账本类型"
            await home.refresh()
            if let original = form.original { form.kind = LedgerEditor(original).kind }
        } catch LedgerManagementError.invalidCurrency {
            home.errorMessage = "请选择显示货币"
        } catch LedgerFailure.sourceChanged {
            home.errorMessage = "账本已变更，请返回后重新编辑。"
            await home.refresh()
        } catch { home.errorMessage = "保存账本失败，请重试。" }
    }
    func clear() {
        start = nil
        end = nil
        home?.preferences.update(["exportStartDate": .string(""), "exportEndDate": .string("")])
    }

    func export(_ book: Fields) {
        guard !busy, !closed, let home else { return }
        busy = true
        let lower = start?.text ?? ""
        let upper = end?.text ?? ""
        transfer = Task {
            defer {
                busy = false
                transfer = nil
            }
            do {
                let file = try await database.exportLedgerCSV(book, start: lower, end: upper, at: Date.now.ms)
                await home.refresh()
                let attachment = try await LedgerShareFile.prepare(file)
                if !closed && !Task.isCancelled { share = attachment }
            } catch {
                if !closed { home.errorMessage = (error as? LedgerFileError)?.errorDescription ?? "导出失败，请重新核对账本。" }
            }
        }
    }
    func chooseFile() {
        guard !busy, !closed, let home,
            let book = home.input?.books.first(where: { $0.recordID == home.currentLedgerID })
        else { return }
        target = book
        importing = true
    }
    func picked(_ selection: Result<URL, any Error>) {
        guard !closed, !busy, let home, let book = target else { return }
        target = nil
        guard case .success(let url) = selection else {
            if case .failure(let error) = selection, (error as? CocoaError)?.code != .userCancelled {
                home.errorMessage = "无法打开所选文件。"
            }
            return
        }
        busy = true
        transfer = Task {
            defer {
                busy = false
                transfer = nil
            }
            do {
                let data = try await LedgerShareFile.read(url)
                try Task.checkCancellation()
                guard home.currentLedgerID == book.recordID else { throw LedgerFailure.sourceChanged }
                let result = try await database.importLedgerCSV(data, into: book, at: Date.now.ms)
                await home.refresh()
                guard !closed else { return }
                var message = "导入完成，已添加 \(result.added) 条记录。"
                if result.skipped > 0 { message += "已跳过 \(result.skipped) 条重复或已删除的记录。" }
                home.errorMessage = message
            } catch {
                guard !closed else { return }
                if let failure = error as? EntryFailure {
                    home.errorMessage = failure.errorDescription
                } else if let failure = error as? LedgerFileError {
                    home.errorMessage = failure.errorDescription
                } else if error as? LedgerFailure == .sourceChanged {
                    home.errorMessage = "当前账本已变更，请重新选择文件。"
                } else if error as? LedgerFailure == .incompleteInventory {
                    home.errorMessage = "库存不足或买卖批次不完整，未导入任何记录。"
                } else {
                    home.errorMessage = "导入失败，请检查 CSV 文件。未写入任何记录。"
                }
            }
        }
    }
    func close() {
        closed = true
        transfer?.cancel()
        target = nil
        share = nil
        removal = nil
        presenting = false
    }
}
