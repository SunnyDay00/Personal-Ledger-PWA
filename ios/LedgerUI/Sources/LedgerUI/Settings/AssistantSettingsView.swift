import LedgerCore
import SwiftUI
import UIKit

struct AssistantSettingsView: View {
    @Bindable var editor: AssistantSettingsModel
    let accent: Color
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let small = RoundedRectangle(cornerRadius: 12)
    private let green = Color.pair(0x15803d, 0x86efac)
    private let red = Color.pair(0xdc2626, 0xfca5a5)
    private let redBackground = Color.pair(0xfef2f2, 0x450a0a)
    private var value: Binding<String> { Binding(get: { editor.draft }, set: { editor.edit($0) }) }

    var body: some View {
        if editor.loading {
            spinner(20).foregroundStyle(Color.secondaryInk).frame(maxWidth: .infinity).padding(.vertical, 80)
        } else {
            VStack(alignment: .leading, spacing: 20) {
                provider
                models
                credentials
                boundaries
                AssistantGuide(accent: accent)
            }
            .onChange(of: phase) { _, newValue in
                if newValue != .active { editor.revealing = false }
            }
            .alert(item: $editor.confirmation) { prompt in
                let id = editor.draftID
                let confirm: Alert.Button =
                    prompt == .remove
                    ? .destructive(Text("删除")) { Task { await editor.confirm(prompt, for: id) } }
                    : .default(Text("同意并保存")) { Task { await editor.confirm(prompt, for: id) } }
                return Alert(
                    title: Text(prompt.title), primaryButton: .cancel(Text("取消")), secondaryButton: confirm)
            }
        }
    }

    private var provider: some View {
        HStack(spacing: 12) {
            if let url = Bundle.module.url(forResource: "deepseek-logo", withExtension: "png"),
                let image = UIImage(contentsOfFile: url.path)
            {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 36, height: 36)
                    .frame(width: 48, height: 48).background(Color.pair(0xeff6ff, 0xdbeafe), in: small)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("DeepSeek").font(.system(size: 14, weight: .semibold)).frame(minHeight: 20)
                caption("当前可用服务商")
            }
            Spacer(minLength: 0)
            LedgerIcon("CheckCircle2", 20).foregroundStyle(Color.positive).accessibilityHidden(true)
        }.padding(16).originalCard()
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                caption("API 地址")
                Text(verbatim: AssistantConfiguration.endpoint).font(.system(size: 14, weight: .medium)).frame(
                    minHeight: 20)
            }.padding(16)
            Color.border.frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                caption("选择模型")
                ForEach(AssistantChoice.allCases, id: \.self) { choice in option(choice) }
            }.padding(16)
        }.originalCard()
    }

    private func option(_ choice: AssistantChoice) -> some View {
        let selected = editor.choice == choice
        return Button {
            Task { await editor.select(choice) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(choice.name).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? accent : Color.ink).frame(minHeight: 20)
                    Text(verbatim: choice.rawValue).font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
                        .frame(minHeight: 16).padding(.top, 2)
                    caption(choice.detail).padding(.top, 4)
                }
                Spacer(minLength: 0)
                LedgerIcon(selected ? "CheckCircle2" : "Circle", 20).foregroundStyle(
                    selected ? accent : Color.border
                )
                .accessibilityHidden(true)
            }
            .padding(13).background(selected ? accent.opacity(0.10) : Color.pair(0xf9fafb, 0x27272a), in: small)
            .overlay(small.strokeBorder(selected ? accent : Color.border, lineWidth: 1))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!editor.canEdit)
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("API Key").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk)
                    .frame(minHeight: 16).padding(.horizontal, 4)
                HStack(spacing: 8) {
                    Group {
                        if editor.revealing {
                            TextField("sk-...", text: value)
                        } else {
                            SecureField("sk-...", text: value)
                        }
                    }
                    .focused($focused).privacySensitive().accessibilityLabel("API Key")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.asciiCapable).font(.system(size: 14)).frame(minHeight: 48)
                    .disabled(!editor.canEdit)
                    Button {
                        let keepFocus = focused
                        editor.revealing.toggle()
                        if keepFocus { Task { @MainActor in focused = true } }
                    } label: {
                        LedgerIcon(editor.revealing ? "EyeOff" : "Eye", 16).padding(8).foregroundStyle(
                            Color.secondaryInk)
                    }
                    .accessibilityLabel(editor.revealing ? "隐藏 API Key" : "显示 API Key")
                }.padding(.horizontal, 16).originalCard(border: focused ? accent : .border)
            }
            if let notice = editor.notice {
                Text(notice.text).font(.system(size: 12))
                    .foregroundStyle(notice.success ? green : red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(notice.success ? Color.pair(0xf0fdf4, 0x052e16) : redBackground, in: small)
            }
            HStack(spacing: 12) {
                Button {
                    editor.test()
                } label: {
                    HStack(spacing: 8) {
                        if editor.testing { spinner(16) } else { LedgerIcon("Wifi", 16) }
                        Text("测试连接")
                    }.frame(maxWidth: .infinity, minHeight: 44).background(Color.disc, in: small)
                }.disabled(!editor.canTest).opacity(editor.canTest ? 1 : 0.4)
                Button {
                    Task { await editor.save() }
                } label: {
                    Text("保存").foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 44)
                        .background(accent, in: small)
                }.disabled(!editor.canSave).opacity(editor.canSave ? 1 : 0.4)
            }.font(.system(size: 14, weight: .semibold))
            if editor.saved {
                Button {
                    editor.confirmation = .remove
                } label: {
                    Text("删除 API Key").font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(Color.negative)
                        .background(redBackground, in: small)
                }.disabled(!editor.canEdit)
            }
        }
    }

    private var boundaries: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                LedgerIcon("ShieldCheck", 16).foregroundStyle(accent)
                Text("保存、同步与数据边界").font(.system(size: 12, weight: .semibold))
            }.frame(minHeight: 20)
            Text(
                "API Key 保存在本机加密数据库中，启用账号同步或 WebDAV 备份后，会写入 D1 设置或 settings.json。旧版整库 JSON 导出也包含密钥。对话、消息及上下文摘要只保存在本机。备份不为密钥额外加密，请妥善保护账号、云盘和导出文件。"
            )
            .font(.system(size: 12)).lineSpacing(5).foregroundStyle(Color.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
    }
    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Color.secondaryInk).frame(minHeight: 16)
    }
    @ViewBuilder private func spinner(_ size: CGFloat) -> some View {
        if reduced {
            LedgerIcon("Loader2", size)
        } else {
            TimelineView(.animation) { frame in
                LedgerIcon("Loader2", size)
                    .rotationEffect(
                        .degrees(
                            360 * frame.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)))
            }
        }
    }
}
