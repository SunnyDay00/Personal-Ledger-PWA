import Foundation
import LedgerCore
import SwiftUI

struct OperationAppearance {
    let label: String
    let icon: String
    let color: Color

    init(_ type: String) {
        switch type {
        case "add": (label, icon, color) = ("新增", "Plus", .positive)
        case "edit": (label, icon, color) = ("编辑", "Edit3", Color(0x3b82f6))
        case "delete": (label, icon, color) = ("删除", "Trash2", .negative)
        case "restore": (label, icon, color) = ("撤回", "RotateCcw", Color(0xf59e0b))
        case "import": (label, icon, color) = ("导入", "Download", Color(0xa855f7))
        case "export": (label, icon, color) = ("导出", "Upload", Color(0x10b981))
        default: (label, icon, color) = (type, "Info", .secondaryInk)
        }
    }

    static func clock(in zone: TimeZone) -> DateFormatter {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = Calendar(identifier: .gregorian)
        clock.timeZone = zone
        clock.dateFormat = "yyyy/MM/dd HH:mm"
        return clock
    }
}

struct OperationHistoryView: View {
    let state: SettingsModel
    let generation: UUID?
    @Environment(\.timeZone) private var zone
    @State private var entries: [LedgerOperation]?
    @State private var failed = false

    var body: some View {
        let clock = OperationAppearance.clock(in: zone)
        LazyVStack(spacing: 0) {
            if let entries {
                if entries.isEmpty {
                    Text("暂无操作记录").font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading).padding(16)
                } else {
                    ForEach(entries) { entry in
                        VStack(spacing: 0) {
                            row(entry, clock: clock)
                            if entry.id != entries.last?.id { Color.disc.frame(height: 1) }
                        }
                    }
                }
            } else if failed {
                Button("读取操作历史失败，点此重试") { Task { await load() } }
                    .font(.system(size: 14)).padding(16)
            } else {
                ProgressView().frame(height: 52)
            }
        }.originalCard().task(id: generation) { await load() }
    }

    private func load() async {
        do {
            let result = try await state.operationHistory()
            guard !Task.isCancelled else { return }
            entries = result
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            entries = nil
            failed = true
        }
    }

    private func row(_ entry: LedgerOperation, clock: DateFormatter) -> some View {
        let meta = OperationAppearance(entry.type)
        let timestamp = entry.timestamp.map { clock.string(from: Date(ms: $0)) } ?? "—"
        return HStack(alignment: .top, spacing: 12) {
            LedgerIcon(meta.icon, 16).foregroundStyle(meta.color)
                .frame(width: 32, height: 32).background(Color.disc, in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(meta.label).font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 4)
                    Text(timestamp).font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                        .fixedSize(horizontal: true, vertical: false)
                }.frame(minHeight: 20)
                Text(entry.text).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    .frame(minHeight: 16).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(16).accessibilityElement(children: .combine)
    }
}
