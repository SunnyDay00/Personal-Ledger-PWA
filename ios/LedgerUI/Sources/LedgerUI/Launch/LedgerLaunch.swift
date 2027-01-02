import LedgerCore
import Observation
import UIKit

/// Scene events may precede the window, protected storage and migration approval.
@MainActor @Observable public final class LedgerLaunch {
    enum Phase {
        case waiting, checking
        case newInstall(UUID)
        case review(MigrationReport)
        case stopped(String, canRestart: Bool)
        case ready(LedgerHomeModel)
    }

    private(set) var phase: Phase = .waiting
    @ObservationIgnored private var database: LedgerDatabase?
    @ObservationIgnored private var pending: ShortcutRequest?
    @ObservationIgnored private var active = false
    @ObservationIgnored private let readImage: @MainActor () -> Data?

    public init() {
        readImage = {
            let pasteboard = UIPasteboard.general
            guard pasteboard.hasImages else { return nil }
            return pasteboard.image?.pngData()
        }
    }

    init(database: LedgerDatabase, readImage: @escaping @MainActor () -> Data?) {
        self.database = database
        self.readImage = readImage
    }

    public func setActive(_ value: Bool) {
        active = value
        if value { _ = deliver() }
    }

    @discardableResult public func open(_ url: URL) -> Bool {
        accept(ShortcutRequest(url: url))
    }

    @discardableResult public func open(_ item: UIApplicationShortcutItem) -> Bool {
        accept(ShortcutRequest(item, clipboard: nil))
    }

    private func accept(_ request: ShortcutRequest?) -> Bool {
        guard let request else { return false }
        switch phase {
        case .stopped, .newInstall: return false
        case .ready(let home):
            guard home.canOpenShortcut else { return false }
        case .waiting, .checking, .review: break
        }
        pending = request
        return deliver()
    }

    private func deliver() -> Bool {
        guard var request = pending else { return false }
        guard active, case .ready(let home) = phase else { return true }
        // Consume before accessing the pasteboard. A system permission dialog
        // can cause a second activation. Denial still opens a draft.
        pending = nil
        guard home.canOpenShortcut else { return false }
        request.clipboard = readImage()
        return home.receive(request)
    }

    func startIfNeeded() async {
        guard case .waiting = phase else { return }
        await inspect()
    }

    func inspect() async {
        switch phase {
        case .waiting, .newInstall, .stopped, .review: break
        case .checking, .ready: return
        }
        phase = .checking
        do {
            if database == nil {
                database = try await Task.detached(priority: .userInitiated) { try LedgerDatabase() }.value
            }
            guard let database else { throw LedgerFailure.unavailable }
            let result = try await database.inspectInstallation()
            switch result {
            case .active: try await showHome(database)
            case .confirmNew(let receipt):
                pending = nil
                phase = .newInstall(receipt)
            case .review(let report): phase = .review(report)
            }
        } catch { await stop(error) }
    }

    func confirmNew(_ receipt: UUID) async {
        guard case .newInstall(let current) = phase, current == receipt, let database else { return }
        phase = .checking
        do {
            try await database.confirmNewInstallation(receipt)
            try await showHome(database)
        } catch { await stop(error) }
    }

    func activate(_ report: MigrationReport) async {
        guard case .review(let current) = phase, current == report, let database else { return }
        phase = .checking
        do {
            try await database.activate(report)
            try await showHome(database)
        } catch { await stop(error) }
    }

    /// Only the failed, unactivated copy may be removed after explicit confirmation.
    func restartCopy() async {
        guard case .stopped(_, true) = phase, let database else { return }
        phase = .checking
        do {
            try await database.discardUnactivatedCopy()
            phase = .waiting
            await inspect()
        } catch { await stop(error) }
    }

    private func showHome(_ database: LedgerDatabase) async throws {
        let home = LedgerHomeModel(database: database)
        await home.refresh()
        guard home.input != nil || home.reauthenticationRequired else { throw LedgerFailure.incomplete }
        if home.onboarding != nil || home.reauthenticationRequired { pending = nil }
        phase = .ready(home)
        _ = deliver()
    }

    private func stop(_ error: Error) async {
        pending = nil
        let failure = error as? LedgerFailure
        let message: String
        switch failure {
        case .keychain, .database:
            message = "无法打开本机账本。请解锁设备，检查签名和钥匙串权限后重试。"
        case .insufficientSpace:
            message = "本机空间不足。请腾出空间后再试，已暂存的数据可以继续核对。"
        case .resetPending:
            message = "旧版有未完成的账号清理。请先在原安装环境中处理。"
        case .sourceChanged:
            message = "读取期间数据发生变化。请重新检查，确认旧版数据完整后再迁移。"
        case .unsupportedFormat:
            message = "发现无法识别的旧版数据格式。请保留原安装和备份。"
        case .noConfirmedSource, .ambiguousSource:
            message = "检测到旧版数据痕迹，无法确认有效账本。请核对签名和原安装，不要卸载应用。"
        case .incompleteInventory:
            message = "买卖账本的库存与流水不一致。请先核对原账本。"
        default:
            message = "未能完成本机数据核对。请保留原安装，解锁设备后重试。"
        }
        let staged = (try? await database?.hasStagedCopy()) == true
        phase = .stopped(message, canRestart: staged && failure == .sourceChanged)
    }
}
