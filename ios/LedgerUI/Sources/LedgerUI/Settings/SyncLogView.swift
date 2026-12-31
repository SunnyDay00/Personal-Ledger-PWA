import LedgerCore
import SwiftUI

struct SyncLogView: View {
    let model: LedgerHomeModel
    @State private var logs: [Fields]?
    private let labels = [
        "settings": "配置数据", "ledgers": "账本列表", "ledger_csv": "账本数据", "transactions": "账目数据", "mixed": "混合更新",
        "full": "全量同步", "restore": "数据恢复", "incremental": "增量同步",
    ]
    private func timestamp(_ ms: Int64) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "MM-dd HH:mm"
        return format.string(from: Date(ms: ms))
    }
    var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            VStack(spacing: 0) {
                ZStack {
                    Text("云端同步日志").font(.system(size: 18, weight: .semibold))
                    HStack {
                        Button("关闭") { model.overlay = nil }.font(.system(size: 16)).foregroundStyle(
                            Color.secondaryInk
                        )
                        .padding(8)
                        Spacer()
                    }.padding(.horizontal, 8)
                }.frame(height: 56).padding(.top, safe.top)
                    .background(Color.card.opacity(0.9)).background(.ultraThinMaterial)
                    .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
                ScrollView {
                    if let logs {
                        if logs.isEmpty {
                            VStack(spacing: 16) {
                                LedgerIcon("FileText", 64)
                                Text("暂无同步记录").font(.system(size: 16))
                            }.foregroundStyle(Color.secondaryInk).opacity(0.5)
                                .frame(maxWidth: .infinity).padding(.vertical, 80)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(logs, id: \.recordID) { log in
                                    if log.recordID != logs.first?.recordID { Color.disc.frame(height: 1) }
                                    entry(log)
                                }
                            }.originalCard()
                        }
                    }
                }.scrollIndicators(.hidden).contentMargins(.top, 16, for: .scrollContent)
                    .contentMargins(.bottom, safe.bottom + 32, for: .scrollContent).padding(.horizontal, 16)
            }.background(Color.page).ignoresSafeArea(.container, edges: .vertical)
        }
        .task(id: model.input?.generation) {
            do {
                let items = try await model.preferences.logs()
                if !Task.isCancelled { logs = Array(items.prefix(50)) }
            } catch { model.errorMessage = "无法读取同步日志" }
        }
        .accessibilityAddTraits(.isModal)
    }

    private func entry(_ log: Fields) -> some View {
        let success = log["status"] == .string("success")
        let verb = log["action"] == .string("download") ? "下载" : "上传"
        let type = log["type"]?.string ?? ""
        let detail = [log["file"]?.string, log["message"]?.string, ["full": "全量对账", "incremental": "增量保存"][type]]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 16) {
            Circle().fill(success ? Color.positive : Color.negative).frame(width: 10, height: 10).padding(.top, 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verb + (success ? "成功" : "失败")).font(.system(size: 16, weight: .medium))
                        .foregroundStyle(success ? Color.pair(0x16a34a, 0x4ade80) : Color.pair(0xdc2626, 0xf87171))
                    Text(labels[type] ?? type).font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.6))
                        .padding(.horizontal, 8).padding(.vertical, 2).background(
                            Color.disc, in: RoundedRectangle(cornerRadius: 6))
                }
                Text(detail.isEmpty ? "无详细信息" : detail).font(.system(size: 14))
                    .foregroundStyle(Color.secondaryInk).lineSpacing(4).fixedSize(
                        horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(timestamp(log["timestamp"]?.millis ?? 0)).font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(Color.secondaryInk.opacity(0.7)).fixedSize().padding(.top, 4)
        }.padding(16)
    }
}

struct DefaultLedgerPicker: View {
    let model: LedgerHomeModel
    @State private var optionsHeight: CGFloat?
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.4).background(.ultraThinMaterial).ignoresSafeArea().onTapGesture {
                    model.settingsDestination = nil
                }
                VStack(spacing: 0) {
                    HStack {
                        Text("选择默认账本").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Button {
                            model.settingsDestination = nil
                        } label: {
                            LedgerIcon("X", 20).foregroundStyle(Color.secondaryInk).padding(4)
                        }
                        .accessibilityLabel("关闭")
                    }.padding(16).background(Color.pair(0xf9fafb, 0x27272a).opacity(0.5))
                        .overlay(alignment: .bottom) { Color.border.frame(height: 1) }
                    ScrollView {
                        options.onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            optionsHeight = $0
                        }
                    }.scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(geometry.size.height * 0.6, optionsHeight ?? geometry.size.height))
                }.frame(maxWidth: 384).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                    .clipShape(RoundedRectangle(cornerRadius: 16)).shadow(radius: 20).padding(16)
            }
        }.accessibilityAddTraits(.isModal)
    }
    private var options: some View {
        VStack(spacing: 0) {
            choice("", "上次使用 (自动)").padding(.bottom, 4)
            Color.border.frame(height: 1).padding(8)
            ForEach(model.input?.books ?? [], id: \.recordID) { book in
                choice(book.recordID, book["name"]?.string ?? "", theme: book["themeColor"]?.string)
                    .padding(.bottom, 4)
            }
        }.padding(8)
    }
    private func choice(_ id: String, _ name: String, theme: String? = nil) -> some View {
        let selected = id == (model.settings["defaultLedgerId"]?.string ?? "")
        let accent = Color(uiColor: model.tint)
        return Button {
            model.preferences.update(["defaultLedgerId": .string(id)])
            model.settingsDestination = nil
            model.play(.click)
        } label: {
            HStack(spacing: 12) {
                if id.isEmpty {
                    LedgerIcon("Clock", 20)
                } else {
                    Circle().fill(Color(Int((theme ?? "").dropFirst(), radix: 16) ?? 0x007aff))
                        .frame(width: 12, height: 12)
                }
                Text(name).font(.system(size: 16, weight: selected ? .medium : .regular))
                Spacer()
                if selected { LedgerIcon("Check", 16) }
            }.padding(12).foregroundStyle(selected ? accent : Color.ink)
                .background(selected ? accent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}
