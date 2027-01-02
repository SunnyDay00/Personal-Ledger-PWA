import LedgerCore
import Observation
import UIKit

/// Scene events may precede the window and access to protected storage.
@MainActor @Observable public final class LedgerLaunch {
    enum Phase {
        case waiting, checking
        case stopped(String)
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
        case .stopped: return false
        case .ready(let home):
            guard home.canOpenShortcut else { return false }
        case .waiting, .checking: break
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
        case .waiting, .stopped: break
        case .checking, .ready: return
        }
        phase = .checking
        do {
            if database == nil {
                database = try await Task.detached(priority: .userInitiated) { try LedgerDatabase() }.value
            }
            guard let database else { throw LedgerFailure.unavailable }
            try await database.openNativeStore()
            try await showHome(database)
        } catch { stop(error) }
    }

    private func showHome(_ database: LedgerDatabase) async throws {
        let home = LedgerHomeModel(database: database)
        await home.refresh()
        guard home.input != nil || home.reauthenticationRequired else { throw LedgerFailure.incomplete }
        if home.onboarding != nil || home.reauthenticationRequired { pending = nil }
        phase = .ready(home)
        _ = deliver()
    }

    private func stop(_ error: Error) {
        pending = nil
        let message: String
        switch error as? LedgerFailure {
        case .keychain, .database:
            message = "无法打开本机账本。请解锁设备，检查签名和钥匙串权限后重试。"
        case .insufficientSpace:
            message = "本机空间不足。请腾出空间后重试。"
        case .unsupportedFormat:
            message = "无法识别本机账本格式。请保留原安装和备份。"
        case .incomplete:
            message = "本机账本不完整或上次迁移尚未完成。请保留原安装和备份，勿卸载应用。"
        case .incompleteInventory:
            message = "买卖账本的库存与流水不一致。请先核对原账本。"
        default:
            message = "未能完成本机数据核对。请保留原安装，解锁设备后重试。"
        }
        phase = .stopped(message)
    }
}
