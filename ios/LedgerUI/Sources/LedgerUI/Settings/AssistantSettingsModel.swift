import Foundation
import LedgerCore
import Observation

@MainActor @Observable final class AssistantSettingsModel {
    enum Confirmation: String, Identifiable {
        case consent, remove
        var id: String { rawValue }
        var title: String {
            switch self {
            case .consent: "使用 AI 查询时，你的问题以及完成查询所需的分类元数据、聚合结果或匹配明细会发送给 DeepSeek。完整数据库和图片附件不会上传。是否同意并保存？"
            case .remove: "确定删除 DeepSeek API Key 吗？删除会同步到账户设置和后续 WebDAV 备份，对话记录会保留。"
            }
        }
    }
    struct Notice {
        let text: String
        let success: Bool
        init(_ text: String, success: Bool = false) {
            self.text = text
            self.success = success
        }
    }

    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private let database: LedgerDatabase
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var probeID = UUID()
    @ObservationIgnored private var closed = false
    private var original: AssistantConfiguration?
    private(set) var loading = true
    private(set) var writing = false
    private(set) var testing = false
    private(set) var notice: Notice?
    private(set) var draftID = UUID()
    var confirmation: Confirmation?
    var revealing = false
    private(set) var draft = ""
    var choice: AssistantChoice { original?.choice ?? .flash }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var saved: Bool { original?.key.isEmpty == false }
    var canEdit: Bool { !closed && original != nil && !writing }
    var canTest: Bool { canEdit && !testing && !trimmed.isEmpty }
    var canSave: Bool {
        canEdit && !trimmed.isEmpty && (trimmed != original?.key || original?.consentAt == nil)
    }

    init(home: LedgerHomeModel, database: LedgerDatabase) {
        self.home = home
        self.database = database
    }

    func load() async {
        guard !closed, !writing else { return }
        do {
            let fresh = try await database.assistantConfiguration()
            guard !closed, !Task.isCancelled, !writing else { return }
            if original != fresh {
                let editing = original != nil && (trimmed != original?.key || confirmation != nil)
                stopTest()
                confirmation = nil
                draftID = UUID()
                revealing = false
                original = fresh
                draft = fresh.key
                notice = editing ? Notice("配置已在其他位置更新，请核对后重新填写。") : nil
            }
        } catch {
            if !closed && !Task.isCancelled { notice = Notice("无法读取 AI 配置，请返回后重试") }
        }
        loading = false
    }

    func edit(_ text: String) {
        guard canEdit else { return }
        stopTest()
        draftID = UUID()
        draft = text
        notice = nil
        confirmation = nil
    }

    func select(_ model: AssistantChoice) async {
        guard canEdit, model != choice else { return }
        await persist(.model(model))
    }

    func save() async {
        guard canSave, let original else { return }
        if original.consentAt == nil {
            confirmation = .consent
            return
        }
        await persist(.saveKey(trimmed, consent: false))
    }

    func confirm(_ prompt: Confirmation, for id: UUID) async {
        guard draftID == id, !closed else { return }
        confirmation = nil
        switch prompt {
        case .consent:
            guard canSave else { return }
            await persist(.saveKey(trimmed, consent: true))
        case .remove:
            guard canEdit, saved else { return }
            await persist(.removeKey)
        }
    }

    private func persist(_ change: AssistantConfiguration.Change) async {
        guard canEdit, let previous = original else { return }
        stopTest()
        draftID = UUID()
        writing = true
        notice = nil
        do {
            let fresh = try await database.changeAssistantConfiguration(
                change, replacing: previous, at: Date.now.ms)
            // A committed write still needs to refresh the queue if the user left the page.
            if !closed {
                original = fresh
                switch change {
                case .model:
                    notice = Notice("已切换到 \(fresh.choice.name)", success: true)
                    home?.play(.click, haptic: .light)
                case .saveKey:
                    draft = fresh.key
                    notice = Notice("API Key 已保存，将随账号设置和 WebDAV 备份同步", success: true)
                    home?.play(.success, haptic: .light)
                case .removeKey:
                    draft = ""
                    revealing = false
                    notice = Notice("API Key 已删除", success: true)
                    home?.play(.delete, haptic: .medium)
                }
            }
            writing = false
            await home?.refresh()
        } catch {
            writing = false
            guard !closed else { return }
            if error as? LedgerFailure == .sourceChanged {
                await load()
                if !closed { notice = Notice("配置已在其他位置更新，请核对后重试。") }
            } else if let failure = error as? AssistantFailure {
                notice = Notice(failure.message)
            } else {
                switch change {
                case .model: notice = Notice("模型切换失败，请重试")
                case .saveKey: notice = Notice("API Key 保存失败，请重试")
                case .removeKey: notice = Notice("API Key 删除失败，请重试")
                }
            }
        }
    }

    @discardableResult func test() -> Task<Void, Never>? {
        guard canTest else { return nil }
        let id = UUID()
        let model = choice
        let secret = trimmed
        probeID = id
        testing = true
        notice = nil
        let check = Task { [weak self, database] in
            let result: Notice
            do {
                try await database.testAssistantConnection(key: secret, choice: model)
                result = Notice("连接成功，\(model.name) 可用", success: true)
            } catch let error as AssistantFailure {
                result = Notice(error.message)
            } catch let error as URLError where error.code == .timedOut {
                result = Notice("DeepSeek 请求超时，请稍后重试")
            } catch {
                result = Notice("无法连接 DeepSeek，请检查网络后重试")
            }
            guard let self, self.probeID == id, !self.closed else { return }
            self.testing = false
            self.probe = nil
            guard !Task.isCancelled else { return }
            self.notice = result
            if result.success { self.home?.play(.success, haptic: .light) }
        }
        probe = check
        return check
    }

    private func stopTest() {
        probeID = UUID()
        probe?.cancel()
        probe = nil
        testing = false
    }

    func close() {
        closed = true
        stopTest()
        revealing = false
        original = nil
        draft = ""
        confirmation = nil
        notice = nil
    }
}
