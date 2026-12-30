import LedgerCore
import SwiftUI

struct SyncIndicator {
    let icon: String
    let color: Color
    let label: String
    let count: Int

    init(input: HomeInput?, status: LedgerSyncStatus) {
        let pending = input?.queued ?? 0
        count = pending
        if input?.loggedIn != true {
            (icon, color, label) = ("Cloud", .unchecked, "本地模式：数据仅保存在本机")
        } else if !status.online {
            (icon, color) = ("WifiOff", .warning)
            label = pending > 0 ? "离线：\(pending) 项待同步" : "离线：恢复联网后继续同步"
        } else if status.syncing {
            (icon, color, label) = ("RefreshCw", Color(0x3b82f6), "正在同步")
        } else if let error = status.error, !error.isEmpty {
            (icon, color) = ("CloudOff", .negative)
            label = "同步失败：\(error)" + (pending > 0 ? "（\(pending) 项待同步）" : "")
        } else if pending > 0 {
            (icon, color, label) = ("CloudUpload", Color(0xf97316), "\(pending) 项待同步")
        } else if let error = input?.lastFailure {
            (icon, color, label) = ("CloudOff", .negative, "同步失败：\(error)")
        } else {
            (icon, color, label) = ("Cloud", .positive, "已同步")
        }
    }
}

struct HomeHeader: View {
    let model: LedgerHomeModel
    @Binding var selection: HomeSelection
    let book: HomeBook
    @Binding var menu: Bool
    let top: CGFloat
    let width: CGFloat
    var statistics = false
    private var nameLimit: CGFloat {
        if statistics { return min(100, max(0, width / 2 - 80)) }
        // Reserve the original control widths and both margins on narrow phones.
        let controls: CGFloat = selection.active ? 28 : 28 + 3 * (12 + 36)
        return min(120, max(0, width - 32 - 44 - controls - 4))
    }
    @State private var loginNotice = false
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if !statistics { model.play(.click, haptic: .light) }
                withAnimation(.easeOut(duration: 0.2)) { menu.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(book.name).font(.system(size: 14, weight: .bold))
                        .lineLimit(1).frame(maxWidth: nameLimit, alignment: .leading).fixedSize(
                            horizontal: true, vertical: false)
                    LedgerIcon("ChevronDown", 12).foregroundStyle(Color.secondaryInk)
                }
                .padding(.horizontal, 12).frame(height: 32)
                .background(Color.panel.opacity(0.5)).background(.ultraThinMaterial)
                .clipShape(Capsule()).smallShadow()
            }
            Spacer(minLength: 4)
            HStack(spacing: 12) {
                if !statistics {
                    Button(selection.active ? "完成" : "选择") {
                        menu = false
                        selection = HomeSelection(active: !selection.active)
                    }
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(accent)
                    if !selection.active {
                        Button {
                            menu = false
                            model.overlay = .budget
                        } label: {
                            disc("PieChart", color: accent)
                        }.accessibilityLabel("预算")
                        Button {
                            menu = false
                            model.overlay = .search
                        } label: {
                            disc("Search", color: .ink)
                        }.accessibilityLabel("搜索")
                    }
                }
                if statistics || !selection.active {
                    cloud
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 16).frame(height: 56)
        .overlay { if statistics { Text("统计").font(.system(size: 16, weight: .semibold)) } }
        .padding(.top, top)
        .background(Color.page.opacity(0.8)).background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Color.ink.opacity(0.05).frame(height: 1) }
        .overlay(alignment: .topLeading) {
            if menu { dropdown.offset(x: 16, y: top + 52).transition(.opacity) }
        }
        .alert("请先在“设置 > 云同步与备份”登录账号。", isPresented: $loginNotice) {
            Button("确定", role: .cancel) {}
        }
    }

    private func disc(_ icon: String, color: Color) -> some View {
        LedgerIcon(icon, 20).foregroundStyle(color).padding(8)
            .background(Color.panel.opacity(0.5)).background(.ultraThinMaterial)
            .clipShape(Circle()).smallShadow()
    }

    private var cloud: some View {
        let status = SyncIndicator(input: model.input, status: model.syncStatus)
        return Button {
            menu = false
            if model.input?.loggedIn == true { model.overlay = .syncLog } else { loginNotice = true }
        } label: {
            Group {
                if status.icon == "RefreshCw" {
                    TimelineView(.animation) { frame in
                        let turn = frame.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                        disc(status.icon, color: status.color).rotationEffect(.degrees(turn * 360))
                    }
                } else {
                    disc(status.icon, color: status.color)
                }
            }
            .overlay(alignment: .topTrailing) {
                if status.count > 0 {
                    Text(status.count > 9 ? "9+" : "\(status.count)")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                        .background(Color(0xf97316), in: Capsule()).offset(x: 4, y: -4)
                }
            }
        }
        .accessibilityLabel(status.label)
    }

    private var dropdown: some View {
        VStack(spacing: 0) {
            ForEach(model.input?.books ?? [], id: \.recordID) { item in
                Button {
                    if model.switchBook(item.recordID) && !statistics { model.play(.success, haptic: .success) }
                    menu = false
                } label: {
                    HStack {
                        Text(item["name"]?.string ?? "").font(.system(size: 14)).lineLimit(statistics ? 1 : nil)
                        Spacer()
                        if item.recordID == book.id { LedgerIcon("Check", 12).foregroundStyle(accent) }
                    }
                    .frame(minHeight: 20).padding(.horizontal, 16).padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
            }
            if !statistics {
                Color.pair(0xf3f4f6, 0x3f3f46).frame(height: 1)
                Text("新建账本 (请去设置)").font(.system(size: 12)).foregroundStyle(accent).frame(height: 40)
            }
        }
        .frame(width: 192).fixedSize(horizontal: false, vertical: true)
        .background(Color.panel).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.pair(0xf3f4f6, 0x3f3f46)))
        .shadow(color: .black.opacity(0.12), radius: 13, y: 10)
    }
}
