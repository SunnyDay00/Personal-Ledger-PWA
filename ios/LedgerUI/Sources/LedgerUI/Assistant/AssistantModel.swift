import Foundation
import LedgerCore
import Network
import Observation

@MainActor @Observable final class AssistantModel {
    enum Prompt: Identifiable {
        case send(AssistantTurn.Input)
        case delete(AssistantConversation)
        case clear
        var id: String {
            switch self {
            case .send: "consent"
            case .delete(let conversation): conversation.id
            case .clear: "clear"
            }
        }
        var title: String {
            switch self {
            case .send: "本次问题及完成查询所需的分类元数据、聚合结果或匹配明细会发送给 DeepSeek；完整数据库和图片不会上传。是否继续？"
            case .delete(let item): "确定删除对话“\(item.title)”吗？"
            case .clear: "确定清空全部 AI 对话吗？此操作无法恢复，API Key 会保留。"
            }
        }
    }

    private let database: LedgerDatabase
    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private var generation: Task<Void, Never>?
    @ObservationIgnored private var summary: Task<Void, Never>?
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    private(set) var history: AssistantHistory?
    private(set) var access: AssistantAccess?
    private(set) var pending: AssistantTurn?
    private(set) var busy = false
    private(set) var generating = false
    private(set) var refreshing = false
    private(set) var questions = AssistantPrompts.initial
    private var connected = true
    var drawer = false
    var prompt: Prompt?
    var draft = ""
    var online: Bool { connected && home?.syncStatus.online == true }
    var messages: [AssistantMessage] {
        if let pending { return pending.context + [pending.reply] }
        return history?.messages ?? []
    }
    var ready: Bool { access?.configured == true }
    private var ledgerID: String { home?.currentLedgerID ?? "" }

    init(home: LedgerHomeModel, database: LedgerDatabase) {
        self.home = home
        self.database = database
    }

    func monitor() async {
        let monitor = NWPathMonitor()
        let stream = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "ledger.assistant.path"))
        defer { monitor.cancel() }
        for await available in stream { connected = available }
    }

    func name(_ id: String) -> String {
        home?.input?.books.first { $0.recordID == id }?["name"]?.string ?? "账本已删除"
    }

    func reload() async {
        do {
            access = try await database.assistantAccess()
            if !busy && !generating {
                history = try await database.assistantHistory(.restore, ledgerID: ledgerID, at: Date.now.ms)
            }
        } catch { home?.errorMessage = "无法读取对话记录，请重试" }
    }

    func change(_ action: AssistantHistory.Action) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            let interrupts: Bool
            switch action {
            case .delete(let id, _): interrupts = history?.active.id == id
            case .select(let id): interrupts = history?.active.id != id
            default: interrupts = true
            }
            if interrupts {
                generation?.cancel()
                await generation?.value
            }
            summary?.cancel()
            await summary?.value
            do {
                var operation = action
                if let latest = history, interrupts {
                    // A stopped answer may have been committed while the drawer was open.
                    switch action {
                    case .delete(let id, _): operation = .delete(id, in: latest)
                    case .clear: operation = .clear(latest)
                    default: break
                    }
                }
                history = try await database.assistantHistory(operation, ledgerID: ledgerID, at: Date.now.ms)
                switch action {
                case .new:
                    draft = ""
                    home?.play(.click, haptic: .light)
                case .clear:
                    draft = ""
                    home?.play(.delete, haptic: .medium)
                case .delete: home?.play(.delete, haptic: .medium)
                default: break
                }
                drawer = false
            } catch {
                home?.errorMessage = "对话记录已变更或无法保存，请重新核对。"
            }
        }
    }

    func confirm(_ item: Prompt) {
        guard let history else { return }
        switch item {
        case .send(let input): send(input, confirmed: true)
        case .delete(let record): change(.delete(record.id, in: history))
        case .clear: change(.clear(history))
        }
    }

    func shuffle() {
        guard let access, ready, !refreshing else { return }
        refreshing = true
        suggestionTask = Task {
            defer { refreshing = false }
            let next = await database.assistantSuggestions(questions, online: online, access: access)
            if !Task.isCancelled {
                questions = next
                home?.play(.click, haptic: .light)
            }
        }
    }

    func stop() { generation?.cancel() }
    func close() {
        stop()
        summary?.cancel()
        suggestionTask?.cancel()
        drawer = false
        prompt = nil
        draft = ""
        questions = AssistantPrompts.initial
    }

    func send(_ input: AssistantTurn.Input, confirmed: Bool = false) {
        guard online, ready, !busy, !generating, let config = access, let active = history?.active else { return }
        if case .question(let text) = input, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        if !config.consented && !confirmed {
            prompt = .send(input)
            return
        }
        generating = true
        summary?.cancel()
        generation = Task {
            defer {
                pending = nil
                generating = false
            }
            await summary?.value
            do {
                try Task.checkCancellation()
                guard let history, history.active.id == active.id else { throw LedgerFailure.sourceChanged }
                if !config.consented {
                    access = try await database.acceptAssistantConsent(config, at: Date.now.ms)
                }
                guard let current = access, current.consented, online else { return }
                try Task.checkCancellation()
                let turn = try await database.beginAssistantTurn(input, in: history, at: Date.now.ms)
                self.history = turn.snapshot
                pending = turn
                if case .question = input { draft = "" }
                let outcome: AssistantTurn.Result
                do {
                    let response = try await database.answerAssistant(turn, access: current)
                    outcome = Task.isCancelled ? .cancelled("") : response
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        outcome = .cancelled("")
                    } else if let failure = error as? AssistantFailure {
                        outcome = .error(failure.message)
                    } else if let error = error as? URLError {
                        outcome = .error(
                            error.code == .timedOut ? "DeepSeek 请求超时，请稍后重试" : "无法连接 DeepSeek，请检查网络后重试")
                    } else {
                        outcome = .error("AI 查询失败，请重试")
                    }
                }
                let saved = try await database.finishAssistantTurn(turn, result: outcome, at: Date.now.ms)
                let next = try await database.assistantHistory(.restore, ledgerID: ledgerID, at: Date.now.ms)
                self.history = next
                if saved.status == .complete {
                    home?.play(.success, haptic: .light)
                    if next.messages.count > 24 {
                        summary = Task {
                            do {
                                try await database.summarizeAssistant(next, access: current)
                                let updated = try await database.assistantHistory(
                                    .restore, ledgerID: ledgerID, at: Date.now.ms)
                                if self.history?.active.id == next.active.id { self.history = updated }
                            } catch {
                                // Summarization is optional. Keep the completed answer.
                            }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { home?.errorMessage = "对话未能保存，请重新核对对话记录。" }
                self.history = try? await database.assistantHistory(.restore, ledgerID: ledgerID, at: Date.now.ms)
            }
        }
    }
}
