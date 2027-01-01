import Foundation
import LedgerCore
import Observation

extension ImageCacheLimit {
    var label: String {
        switch self {
        case .mb50: "50 MB"
        case .mb100: "100 MB"
        case .mb200: "200 MB"
        case .mb500: "500 MB"
        case .gb1: "1 GB"
        }
    }
}

extension ImageCacheStatus {
    var summary: String {
        let megabytes = LedgerMath.rounded(Decimal(bytes) / 1_048_576)
        let amount = megabytes.formatted(
            .number.locale(Locale(identifier: "zh_CN")).grouping(.never).precision(.fractionLength(2)))
        return "\(count) 张 (\(amount) MB)"
    }
}

@MainActor @Observable final class ImageCacheModel {
    struct Confirmation: Identifiable {
        let id = UUID()
        let status: ImageCacheStatus
    }
    enum Action {
        case select(ImageCacheLimit)
        case clear(Confirmation)
    }
    @ObservationIgnored private weak var home: LedgerHomeModel?
    @ObservationIgnored private let database: LedgerDatabase
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var closed = false
    private(set) var status: ImageCacheStatus?
    private(set) var failed = false
    private(set) var saving = false
    var confirmation: Confirmation?

    init(home: LedgerHomeModel, database: LedgerDatabase) {
        self.home = home
        self.database = database
    }

    func close() {
        closed = true
        confirmation = nil
        status = nil
    }

    func load() async {
        guard !closed else { return }
        revision += 1
        let current = revision
        do {
            let fresh = try await database.imageCacheStatus()
            guard !closed, revision == current else { return }
            status = fresh
            failed = false
        } catch {
            guard !closed, revision == current else { return }
            failed = true
            status = nil
        }
    }

    func askToClear() {
        guard !closed, !saving, let status else { return }
        confirmation = Confirmation(status: status)
    }

    func apply(_ action: Action) async {
        guard let home, !closed, !saving, let status else { return }
        saving = true
        revision += 1
        defer { saving = false }
        do {
            switch action {
            case .select(let limit):
                if try await database.setImageCacheLimit(limit, from: status, at: Date.now.ms) {
                    await home.refresh()
                }
            case .clear(let request):
                confirmation = nil
                let result = try await database.clearImageCache(confirmed: request.status)
                guard !closed else { return }
                home.play(.delete)
                if result.count > 0 {
                    home.errorMessage = "已保留 \(result.count) 张仍被流水引用且没有其他可用副本的本地图片。"
                }
            }
        } catch {
            guard !closed else { return }
            switch error as? LedgerFailure {
            case .sourceChanged: home.errorMessage = "图片缓存或设置已变化，请重新确认。"
            case .busy: home.errorMessage = "正在同步或备份，请稍后重试。"
            default: home.errorMessage = "图片缓存操作失败，请重试。"
            }
        }
        await load()
    }
}
