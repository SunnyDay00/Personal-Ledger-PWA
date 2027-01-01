import Foundation
import LedgerCore
import Observation

@MainActor @Observable final class OnboardingModel {
    enum Screen: Hashable { case intro, create, auth, restore }
    enum Activity { case creating, signingIn, migrating, restoring }
    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private let database: LedgerDatabase
    let scope: SettingsScope
    private(set) var screen: Screen = .intro
    private(set) var activity: Activity?
    var busy: Bool { activity != nil }
    var name = "个人生活" { didSet { createError = nil } }
    private(set) var createError: String?
    var form = LoginForm()
    var loginError: String?
    var picking = false
    var backup: FirstRunBackup?

    init(home: LedgerHomeModel, database: LedgerDatabase, scope: SettingsScope) {
        self.home = home
        self.database = database
        self.scope = scope
    }

    func show(_ next: Screen, registering: Bool = false) {
        guard home != nil, !busy else { return }
        form = LoginForm()
        form.registering = registering
        loginError = nil
        backup = nil
        picking = false
        screen = next
    }

    func close() {
        home = nil
        form = LoginForm()
        loginError = nil
        backup = nil
        picking = false
        activity = nil
    }

    func create() async {
        guard screen == .create, !busy, let home else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            createError = "请输入账本名称"
            return
        }
        activity = .creating
        defer { activity = nil }
        do {
            try await database.createFirstLedger(name: name, matching: scope, at: Date.now.ms)
            home.play(.success, haptic: .success)
            await home.refresh()
        } catch {
            createError = "账本创建失败，请检查本机存储空间后重试。"
            if error as? LedgerFailure == .sourceChanged { await home.refresh() }
        }
    }

    func signIn() async {
        guard screen == .auth, !busy, let home else { return }
        loginError = nil
        activity = .signingIn
        defer { activity = nil }
        do {
            try await database.signInForSetup(form, ledgerName: name, matching: scope) { [weak self] in
                await self?.showMigration()
            }
            form = LoginForm()
            await home.refresh()
        } catch {
            if form.registering && activity == .migrating {
                loginError = "注册成功，云端数据未恢复。请切换到登录后重试。"
            } else {
                loginError = (error as? TransferFailure)?.message ?? (form.registering ? "注册失败" : "登录失败")
            }
            if error as? LedgerFailure == .sourceChanged { await home.refresh() }
        }
    }

    private func showMigration() {
        if activity == .signingIn { activity = .migrating }
    }

    nonisolated private static func read(_ url: URL) async throws -> Data {
        guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw LedgerFailure.invalidRecord }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        return try Data(contentsOf: url)
    }

    func pick(_ result: Result<URL, Error>) async {
        guard screen == .restore, home != nil, !busy, backup == nil else { return }
        activity = .restoring
        defer { activity = nil }
        do {
            let url = try result.get()
            let bytes = try await Self.read(url)
            let value = try await database.prepareFirstRunBackup(bytes, matching: scope)
            guard home != nil else { return }
            if value.hasWebDAV || value.hasAIKey {
                backup = value
            } else {
                try await restore(value, webDAV: false, aiKey: false)
            }
        } catch { await failed(error) }
    }

    func confirm(_ value: FirstRunBackup, webDAV: Bool, aiKey: Bool) async {
        guard screen == .restore, home != nil, !busy, backup?.id == value.id else { return }
        activity = .restoring
        backup = nil
        defer { activity = nil }
        do { try await restore(value, webDAV: webDAV, aiKey: aiKey) } catch { await failed(error) }
    }

    private func restore(_ value: FirstRunBackup, webDAV: Bool, aiKey: Bool) async throws {
        guard let home else { return }
        try await database.restoreFirstRunBackup(
            value, includeWebDAV: webDAV, includeAIKey: aiKey, at: Date.now.ms)
        await home.refresh()
        if home.onboarding == nil && home.book != nil { home.errorMessage = "本地备份已恢复" }
    }

    private func failed(_ error: Error) async {
        guard let home, !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else {
            return
        }
        if error as? LedgerFailure == .sourceChanged {
            await home.refresh()
        } else if error as? LedgerFailure == .insufficientSpace {
            home.errorMessage = "存储空间不足，未恢复任何数据。"
        } else {
            home.errorMessage = "文件解析失败，请确认是正确的备份文件"
        }
    }
}
