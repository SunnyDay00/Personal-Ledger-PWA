import LedgerCore
import SwiftUI

public struct LedgerRoot: View {
    private let launch: LedgerLaunch
    @State private var restarting = false

    public init(launch: LedgerLaunch) { self.launch = launch }

    public var body: some View {
        Group {
            switch launch.phase {
            case .ready(let home):
                LedgerShell(model: home)
            case .waiting, .checking:
                ZStack {
                    Color.page.ignoresSafeArea()
                    ProgressView("正在核对本机账本…")
                }
            case .newInstall(let receipt):
                NavigationStack {
                    List {
                        Section {
                            Text("没有发现旧版账本。")
                            Text("如果你刚覆盖安装或更换过签名，原账本可能暂时无法读取。请先确认使用了原签名和原数据容器。")
                        }
                        Section {
                            Button("确认是新装，继续") { Task { await launch.confirmNew(receipt) } }
                            retry
                        } footer: {
                            Text("确认后进入欢迎页，可创建账本、登录或从备份恢复。")
                        }
                    }.navigationTitle("确认新安装")
                }
            case .review(let report):
                NavigationStack {
                    List {
                        Section {
                            LabeledContent("来源", value: report.database)
                            count("账本记录", "ledgers", report)
                            count("分类记录", "categories", report)
                            count("流水记录", "transactions", report)
                            count("待同步记录", "syncQueue", report)
                        } footer: {
                            Text("数量包含旧版的删除标记。确认后使用已核对的本机副本，保留旧版数据。")
                        }
                        Section("图片附件") {
                            count("已缓存图片", "images", report)
                            count("待上传原图", "pending_uploads", report)
                            LabeledContent("本机缺少的图片", value: String(report.remoteOnlyAttachments))
                            if report.remoteOnlyAttachments > 0 {
                                Text("本机只保存了部分图片的引用。登录原账号后才能尝试从云端读取。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if !report.otherDatabases.isEmpty {
                            Section("另有旧库，本次不合并") {
                                ForEach(report.otherDatabases, id: \.self) { Text($0) }
                            }
                        }
                        Section {
                            Button("确认迁移并打开账本") { Task { await launch.activate(report) } }
                            retry
                        } footer: {
                            Text("核对和迁移不访问云端。进入账本后将按原有设置运行同步。")
                        }
                    }.navigationTitle("核对旧版数据")
                }
            case .stopped(let message, let canRestart):
                NavigationStack {
                    List {
                        Section { Text(message) }
                        Section {
                            retry
                            if canRestart {
                                Button("重新读取旧版副本", role: .destructive) { restarting = true }
                            }
                        }
                    }.navigationTitle("暂时无法打开账本")
                }
            }
        }
        .task { await launch.startIfNeeded() }
        .confirmationDialog("重新读取旧版数据？", isPresented: $restarting, titleVisibility: .visible) {
            Button("丢弃暂存副本并重新读取", role: .destructive) { Task { await launch.restartCopy() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清除尚未启用的本机迁移副本。旧版账本、已启用的账本和云端数据均保留。")
        }
    }

    private var retry: some View {
        Button("重新检查") { Task { await launch.inspect() } }
    }

    private func count(_ label: String, _ table: String, _ report: MigrationReport) -> some View {
        LabeledContent(label, value: String(report.counts[table] ?? 0))
    }
}
