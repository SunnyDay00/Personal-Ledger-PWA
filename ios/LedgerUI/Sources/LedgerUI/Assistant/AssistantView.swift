import Combine
import LedgerCore
import SwiftUI
import UIKit

struct AssistantView: View {
    let model: LedgerHomeModel
    @Bindable var chat: AssistantModel
    let safe: EdgeInsets
    @State private var focused = false
    @State private var nearBottom = true
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        GeometryReader { frame in
            ZStack(alignment: .leading) {
                if let history = chat.history {
                    VStack(spacing: 0) {
                        header(history)
                        timeline(width: frame.size.width)
                        if chat.ready { composer }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if chat.drawer, let history = chat.history {
                    drawer(history, width: frame.size.width).zIndex(1)
                }
            }
            .background(Color.page)
            .animation(reduced ? nil : .easeOut(duration: 0.2), value: chat.drawer)
        }
        .task { await chat.monitor() }
        .task(id: model.showingAssistant) {
            if model.showingAssistant {
                await chat.reload()
            } else {
                focused = false
                model.assistantKeyboardVisible = false
            }
        }
        .onChange(of: model.input?.generation) { _, _ in
            if model.showingAssistant { Task { await chat.reload() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if model.showingAssistant && focused { model.assistantKeyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            model.assistantKeyboardVisible = false
        }
        .onDisappear { model.assistantKeyboardVisible = false }
        .alert(item: $chat.prompt) { item in
            let accept: Alert.Button
            if case .send = item {
                accept = .default(Text("确定")) { chat.confirm(item) }
            } else {
                accept = .destructive(Text("确定")) { chat.confirm(item) }
            }
            return Alert(title: Text(item.title), primaryButton: .cancel(Text("取消")), secondaryButton: accept)
        }
    }

    private func header(_ history: AssistantHistory) -> some View {
        HStack(spacing: 12) {
            Button {
                focused = false
                chat.drawer = true
            } label: {
                LedgerIcon("PanelLeft", 20).frame(width: 36, height: 36)
                    .background(Color.panel.opacity(0.75), in: Circle()).smallShadow()
            }.accessibilityLabel("打开对话记录")
            VStack(spacing: 2) {
                Text("AI 数据助手").font(.system(size: 14, weight: .semibold))
                Text(chat.name(history.active.defaultLedgerID) + " · " + (chat.access?.modelName ?? "DeepSeek"))
                    .font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
            }.lineLimit(1).frame(maxWidth: .infinity)
            Button {
                focused = false
                chat.change(.new)
            } label: {
                LedgerIcon("SquarePen", 16).foregroundStyle(.white).frame(width: 36, height: 36)
                    .background(accent, in: Circle()).smallShadow()
            }.disabled(chat.busy).accessibilityLabel("新对话")
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
        .frame(height: safe.top + 60, alignment: .bottom)
        .background(Color.page.opacity(0.85)).background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Color.ink.opacity(0.05).frame(height: 1) }
    }

    private func timeline(width: CGFloat) -> some View {
        let messages = chat.messages
        return ScrollView {
            VStack(spacing: 16) {
                if !chat.ready {
                    configuration
                } else if messages.isEmpty {
                    suggestions(width: width)
                } else {
                    ForEach(messages) { message in
                        AssistantBubble(
                            message: message, chat: chat, accent: accent, width: max(0, min(672, width - 32)))
                    }
                }
            }.frame(maxWidth: 672).frame(maxWidth: .infinity).padding(16)
        }
        .scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height - geometry.visibleRect.maxY <= 72
        } action: { _, near in
            nearBottom = near
        }
        .onChange(of: chat.history?.active.id, initial: true) { _, _ in
            position.scrollTo(edge: messages.isEmpty || !chat.ready ? .top : .bottom)
        }
        .onChange(of: messages.last?.id) { _, _ in
            if chat.generating || nearBottom { position.scrollTo(edge: messages.isEmpty ? .top : .bottom) }
        }
        .onChange(of: messages.last?.status) { _, _ in
            if nearBottom { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: model.assistantKeyboardVisible) { _, _ in
            if nearBottom && !messages.isEmpty { position.scrollTo(edge: .bottom) }
        }
        .overlay(alignment: .bottomTrailing) {
            if !nearBottom && !messages.isEmpty && chat.ready {
                Button {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.25)) { position.scrollTo(edge: .bottom) }
                } label: {
                    LedgerIcon("ChevronDown", 20).foregroundStyle(accent).frame(width: 40, height: 40)
                        .background(Color.card.opacity(0.9), in: Circle()).background(
                            .ultraThinMaterial, in: Circle()
                        )
                        .shadow(color: .black.opacity(0.16), radius: 12, y: 8)
                }.accessibilityLabel("回到对话底部").padding(.trailing, 20).padding(.bottom, 16)
            }
        }
    }

    private var configuration: some View {
        VStack(spacing: 0) {
            LedgerIcon("KeyRound", 28).foregroundStyle(accent).frame(width: 56, height: 56)
                .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 16)).padding(.bottom, 16)
            Text("先配置 DeepSeek").font(.system(size: 16, weight: .semibold)).padding(.bottom, 8)
            Text("API 地址已配置好，选择模型并填写你自己的 API Key 即可使用。")
                .font(.system(size: 12)).lineSpacing(5).multilineTextAlignment(.center)
                .foregroundStyle(Color.secondaryInk).padding(.bottom, 20)
            Button {
                model.select(.settings)
            } label: {
                Text("前往 AI 设置").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44).background(
                        accent, in: RoundedRectangle(cornerRadius: 12))
            }
        }.padding(24).frame(maxWidth: 384).background(Color.card, in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.border)).smallShadow().padding(.top, 48)
    }

    private func suggestions(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let url = Bundle.module.url(forResource: "deepseek-logo", withExtension: "png"),
                let image = UIImage(contentsOfFile: url.path)
            {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 56, height: 56)
                    .frame(width: 80, height: 80).background(
                        Color.pair(0xeff6ff, 0xdbeafe), in: RoundedRectangle(cornerRadius: 22.4)
                    )
                    .shadow(color: Color(0x3b82f6).opacity(0.15), radius: 8, y: 6).accessibilityLabel("DeepSeek")
                    .padding(.bottom, 16)
            }
            Text("问问你的账本").font(.system(size: 18, weight: .semibold))
            Text("只读查询，按需发送聚合结果或匹配明细，不会上传附件。").font(.system(size: 12))
                .lineSpacing(5).multilineTextAlignment(.center).foregroundStyle(Color.secondaryInk)
                .padding(.top, 8).padding(.bottom, 28)
            HStack {
                Text("试试这样问").foregroundStyle(Color.secondaryInk)
                Spacer()
                Button {
                    chat.shuffle()
                } label: {
                    HStack(spacing: 6) {
                        LedgerIcon("RefreshCw", 14)
                        Text(chat.refreshing ? "生成中" : "换一批")
                    }.padding(.horizontal, 10).padding(.vertical, 6).foregroundStyle(accent)
                }.accessibilityLabel("换一批推荐问题").disabled(chat.refreshing)
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 4).padding(.bottom, 8)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: width >= 640 ? 2 : 1),
                spacing: 8
            ) {
                ForEach(chat.questions, id: \.self) { text in
                    Button {
                        chat.send(.question(text))
                    } label: {
                        Text(text).font(.system(size: 14)).lineSpacing(4)
                            .multilineTextAlignment(.leading).frame(
                                maxWidth: .infinity, minHeight: 20, alignment: .leading
                            )
                            .padding(16).originalCard()
                    }.disabled(chat.refreshing || chat.generating || !chat.online)
                }
            }
        }.padding(.top, 32).frame(maxWidth: 512)
    }

    private var composer: some View {
        let disabled =
            !chat.generating
            && (chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !chat.online)
        let shape = RoundedRectangle(cornerRadius: 22.4)
        return HStack(alignment: .bottom, spacing: 8) {
            let placeholder = chat.online ? "你有什么问题吗？" : "当前离线，只能查看历史"
            AssistantComposer(
                text: $chat.draft, focused: $focused, enabled: chat.online && !chat.generating,
                placeholder: placeholder
            ) {
                chat.send(.question(chat.draft))
            }.overlay(alignment: .leading) {
                if chat.draft.isEmpty {
                    Text(placeholder).font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }.padding(.horizontal, 8)
            Button {
                if chat.generating { chat.stop() } else { chat.send(.question(chat.draft)) }
            } label: {
                LedgerIcon(chat.generating ? "Square" : "ArrowUp", 16).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(chat.generating ? Color.pair(0x3f3f46, 0x52525b) : accent, in: Circle())
            }.disabled(disabled).opacity(disabled ? 0.35 : 1).accessibilityLabel(chat.generating ? "停止生成" : "发送")
        }
        .padding(8).frame(maxWidth: 672).background(Color.card.opacity(0.85), in: shape)
        .background(.ultraThinMaterial, in: shape).overlay(shape.strokeBorder(Color.white.opacity(0.35)))
        .shadow(color: .black.opacity(0.15), radius: 17, y: 10).padding(.horizontal, 12)
        .padding(.bottom, model.assistantKeyboardVisible ? 8 : 92)
    }

    private func drawer(_ history: AssistantHistory, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Button {
                chat.drawer = false
            } label: {
                Color.black.opacity(0.35).background(.ultraThinMaterial)
            }
            .accessibilityLabel("关闭对话记录").transition(.opacity)
            VStack(spacing: 0) {
                HStack {
                    Text("对话记录").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button("新对话") { chat.change(.new) }.font(.system(size: 14, weight: .semibold)).foregroundStyle(
                        accent)
                }.padding(.horizontal, 16).padding(.bottom, 12).frame(height: safe.top + 64, alignment: .bottom)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(history.conversations) { item in
                            historyRow(item, selected: item.id == history.active.id)
                        }
                    }.padding(12)
                }.scrollIndicators(.hidden)
                Divider()
                Button {
                    chat.prompt = .clear
                } label: {
                    Text("清空全部对话").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.negative)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.pair(0xfef2f2, 0x450a0a), in: RoundedRectangle(cornerRadius: 12))
                }.padding(12).padding(.bottom, safe.bottom)
            }.disabled(chat.busy).frame(width: min(384, width * 0.86)).background(Color.page)
                .shadow(color: .black.opacity(0.2), radius: 20).transition(.move(edge: .leading))
        }.accessibilityAddTraits(.isModal)
    }

    private func historyRow(_ item: AssistantConversation, selected: Bool) -> some View {
        let date = Date(ms: item.updatedAt)
        let stamp =
            Calendar.current.isDateInToday(date)
            ? date.formatted(
                .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "zh_CN")))
            : date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "zh_CN")))
        let shape = RoundedRectangle(cornerRadius: 16)
        return HStack(spacing: 0) {
            Button {
                chat.change(.select(item.id))
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: 14, weight: .medium))
                    HStack(spacing: 8) {
                        Text(chat.name(item.defaultLedgerID))
                        Text(stamp)
                    }.font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                }.lineLimit(1).padding(.horizontal, 12).padding(.vertical, 10).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            Button {
                chat.prompt = .delete(item)
            } label: {
                LedgerIcon("Trash2", 16).foregroundStyle(Color.negative).padding(12)
            }.accessibilityLabel("删除对话")
        }.padding(4).background(selected ? accent.opacity(0.1) : Color.card, in: shape)
            .overlay(shape.strokeBorder(selected ? accent.opacity(0.3) : .clear))
    }
}
