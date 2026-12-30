import LedgerCore
import SwiftUI
import UIKit

struct AssistantBubble: View {
    let message: AssistantMessage
    let chat: AssistantModel
    let accent: Color
    let width: CGFloat
    @State private var copied = false
    @State private var expanded = false

    private var thinking: String {
        let options = ["正在思考中…", "请稍等，我在整理思路…", "让我仔细想一想…", "我正在认真分析…", "正在梳理你的问题…"]
        let hash = message.id.utf16.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) }
        return options[Int(hash) % options.count]
    }

    var body: some View {
        if message.role == .user {
            Text(verbatim: message.content).foregroundStyle(.white).font(.system(size: 14)).lineSpacing(7)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(
                    accent,
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6,
                        topTrailingRadius: 20)
                )
                .smallShadow().frame(maxWidth: width * 0.86, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            response.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var response: some View {
        let waiting = message.status == .streaming && message.content.isEmpty
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 6, bottomTrailingRadius: 20, topTrailingRadius: 20)
        let error = message.status == .error
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if waiting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(thinking)
                    }.padding(.vertical, 4).foregroundStyle(Color.secondaryInk)
                } else {
                    AssistantText(content: message.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(
                            error
                                ? Color.pair(0xdc2626, 0xf87171)
                                : message.status == .cancelled ? Color.secondaryInk : Color.ink)
                }
            }.font(.system(size: 14)).padding(.horizontal, 16).padding(.vertical, 12)
                .background(Color.card, in: shape)
                .overlay(shape.strokeBorder(error ? Color.pair(0xfecaca, 0x7f1d1d) : Color.border)).smallShadow()
            if !message.queryTraces.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            LedgerIcon("ChevronDown", 12).rotationEffect(.degrees(expanded ? 0 : -90))
                            Text("查询依据").fontWeight(.medium)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.accessibilityValue(expanded ? "已展开" : "已收起")
                    if expanded {
                        ForEach(Array(message.queryTraces.enumerated()), id: \.offset) { _, trace in
                            traceBlock(trace)
                        }
                    }
                }.font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 8).padding(.horizontal, 8)
            }
            if message.status != .streaming {
                HStack(spacing: 4) {
                    Button {
                        UIPasteboard.general.string = message.content
                        copied = true
                    } label: {
                        LedgerIcon(copied ? "Check" : "Copy", 14).padding(6)
                    }.accessibilityLabel("复制回复")
                        .task(id: copied) {
                            if copied {
                                try? await Task.sleep(for: .milliseconds(1200))
                                if !Task.isCancelled { copied = false }
                            }
                        }
                    Button {
                        chat.send(.retry(message.id))
                    } label: {
                        LedgerIcon("RefreshCw", 14).padding(6)
                    }.disabled(chat.generating || !chat.online).accessibilityLabel("重新生成")
                }.foregroundStyle(Color.secondaryInk).padding(.top, 6).padding(.horizontal, 8)
            }
        }.frame(maxWidth: width * (waiting ? 0.86 : 0.94), alignment: .leading)
    }

    private func traceBlock(_ item: AssistantTrace) -> some View {
        let books = item.ledgerNames.isEmpty ? "未指定账本" : item.ledgerNames.joined(separator: "、")
        return VStack(alignment: .leading, spacing: 2) {
            Text(item.label).fontWeight(.medium).foregroundStyle(Color.ink)
            Text(books + (item.dateRange.map { " · " + $0 } ?? ""))
            if !item.filters.isEmpty { Text(item.filters.joined(separator: "；")) }
            if let count = item.recordCount { Text("\(count) 条" + (item.truncated ? " · 结果已截断" : "")) }
        }.foregroundStyle(Color.secondaryInk)
    }
}

/// Render table cells locally. Model text never causes image or web requests.
struct AssistantText: View {
    let content: String
    enum Block: Equatable {
        case paragraph(String)
        case table([[String]])
    }

    static func blocks(_ content: String) -> [Block] {
        let lines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        func row(_ line: String) -> [String] {
            line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                .replacingOccurrences(of: "\\|", with: "\u{001f}").components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{001f}", with: "|") }
        }
        var output: [Block] = []
        var cursor = 0
        while cursor < lines.count {
            let text = lines[cursor]
            cursor += 1
            if text.contains("|"), cursor < lines.count, lines[cursor].contains("-"),
                lines[cursor].range(of: #"^\s*\|?[\s:|-]+\|?\s*$"#, options: .regularExpression) != nil
            {
                var cells = [row(text)]
                cursor += 1
                while cursor < lines.count && lines[cursor].contains("|") {
                    cells.append(row(lines[cursor]))
                    cursor += 1
                }
                output.append(.table(cells))
            } else if !text.isEmpty {
                output.append(
                    .paragraph(
                        text.replacingOccurrences(of: #"^[-*]\s+"#, with: "• ", options: .regularExpression)))
            }
        }
        return output
    }

    private func inline(_ text: String) -> Text {
        let style = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var formatted = try? AttributedString(markdown: text, options: style) else {
            return Text(verbatim: text)
        }
        formatted.link = nil
        return Text(formatted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(content).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let text):
                    inline(text).lineSpacing(7).textSelection(.enabled)
                case .table(let rows):
                    ScrollView(.horizontal) {
                        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                            ForEach(rows.indices, id: \.self) { i in
                                GridRow {
                                    ForEach(rows[i].indices, id: \.self) { j in
                                        inline(rows[i][j]).font(
                                            .system(size: 12, weight: i == 0 ? .semibold : .regular)
                                        )
                                        .fixedSize().padding(.horizontal, 12).padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }.background(i == 0 ? Color.pair(0xf9fafb, 0x27272a) : .clear)
                                    .overlay(alignment: .top) { if i > 0 { Divider() } }
                            }
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.border))
                }
            }
        }
    }
}
