import LedgerCore
import SwiftUI
import UIKit

/// Only predefined events are accepted. No dynamic messages, request data,
/// credentials or ledger contents are collected. The buffer is memory-only.
@MainActor @Observable final class DeviceDiagnostics {
    enum Event: String {
        case enabled = "已开启调试模式"
        case foreground = "应用进入前台"
        case background = "应用进入后台"
        case online = "网络已连接"
        case offline = "网络已断开"
        case syncStart = "开始同步"
        case syncStop = "同步结束"
        case syncFailed = "同步出错"
        case refresh = "已刷新本机数据"
    }
    struct Record: Identifiable {
        let id = UUID()
        let timestamp = Date()
        let event: Event
    }

    private(set) var enabled = false
    private(set) var records: [Record] = []
    var showing = false

    func start() {
        guard !enabled else { return }
        enabled = true
        append(.enabled)
    }

    func append(_ event: Event) {
        guard enabled else { return }
        records.insert(Record(event: event), at: 0)
        if records.count > 100 { records.removeLast() }
    }

    func clear() { records.removeAll() }
    func stop() {
        guard enabled else { return }
        enabled = false
        showing = false
        clear()
    }
}

struct DiagnosticsOverlay: View {
    let model: LedgerHomeModel
    @Bindable var state: DeviceDiagnostics
    @Environment(\.scenePhase) private var phase
    @State private var anchor: CGPoint?
    @GestureState private var translation = CGSize.zero

    private func point(_ size: CGSize, offset: CGSize) -> CGPoint {
        let origin = anchor ?? CGPoint(x: size.width - 48, y: size.height - 124)
        return CGPoint(
            x: max(46, min(size.width - 46, origin.x + offset.width)),
            y: max(24, min(size.height - 24, origin.y + offset.height)))
    }

    var body: some View {
        GeometryReader { geometry in
            Button {
                state.showing = true
            } label: {
                Label("调试", systemImage: "terminal").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.glass)
            .accessibilityLabel("打开本机诊断")
            .simultaneousGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .updating($translation) { value, delta, _ in delta = value.translation }
                    .onEnded { anchor = point(geometry.size, offset: $0.translation) }
            )
            .position(point(geometry.size, offset: translation))
        }
        .onChange(of: phase) { _, next in
            if next == .active { state.append(.foreground) }
            if next == .background { state.append(.background) }
        }
        .onChange(of: model.syncStatus.online) { _, online in state.append(online ? .online : .offline) }
        .onChange(of: model.syncStatus.syncing) { _, syncing in
            state.append(syncing ? .syncStart : (model.syncStatus.error == nil ? .syncStop : .syncFailed))
        }
        .onChange(of: model.input?.generation) { _, _ in state.append(.refresh) }
        .sheet(isPresented: $state.showing) { panel }
    }

    private var panel: some View {
        NavigationStack {
            List {
                Section("运行状态") {
                    LabeledContent("应用版本", value: LedgerRelease.history.first?.version ?? "—")
                    LabeledContent("系统版本", value: UIDevice.current.systemVersion)
                    LabeledContent("网络", value: model.syncStatus.online ? "在线" : "离线")
                    LabeledContent(
                        "同步",
                        value: model.syncStatus.syncing ? "进行中" : (model.syncStatus.error == nil ? "空闲" : "出错"))
                    LabeledContent("待同步", value: String(model.input?.queued ?? 0))
                }
                Section {
                    if state.records.isEmpty { Text("暂无事件").foregroundStyle(.secondary) }
                    ForEach(state.records) { record in
                        HStack {
                            Text(record.timestamp, format: .dateTime.hour().minute().second())
                                .monospacedDigit().foregroundStyle(.secondary)
                            Text(record.event.rawValue)
                        }.font(.footnote)
                    }
                } header: {
                    HStack {
                        Text("本次运行事件")
                        Spacer()
                        Button("清空") { state.clear() }.disabled(state.records.isEmpty)
                    }
                } footer: {
                    Text("仅在本机内存中保留最近 100 条状态变化。关闭调试模式后清空。")
                }
            }
            .navigationTitle("本机诊断").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { state.showing = false } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
