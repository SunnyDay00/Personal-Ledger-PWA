import LedgerCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct BookSettingsView: View {
    let model: LedgerHomeModel
    @Bindable var state: BookSettingsModel
    private var books: [Fields] { model.input?.books ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .trailing, spacing: 12) {
                SearchDateControl(label: "导出开始日期（可选）", day: $state.start, stacked: true)
                SearchDateControl(label: "导出结束日期（可选）", day: $state.end, stacked: true)
                Button(action: state.clear) {
                    Text("清空筛选").font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(16).originalCard()
            VStack(spacing: 0) {
                ForEach(books, id: \.recordID) { book in
                    if book.recordID != books.first?.recordID { Color.disc.frame(height: 1) }
                    row(book)
                }
            }.originalCard().padding(.top, 8)
            Text("导入数据").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk)
                .padding(.horizontal, 8).padding(.top, 24).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 12) {
                Text("支持导入 CSV 账单数据到当前账本。").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                Button(action: state.chooseFile) {
                    HStack(spacing: 8) {
                        LedgerIcon("Upload", 16)
                        Text("选择 CSV 文件").font(.system(size: 14, weight: .medium))
                    }.foregroundStyle(Color(uiColor: model.tint))
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        .overlay(
                            RoundedRectangle(cornerRadius: 12).strokeBorder(
                                Color.pair(0xe5e7eb, 0x3f3f46), style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                }
            }.padding(16).originalCard()
        }.buttonStyle(.plain).disabled(state.busy || model.saving)
            .fileImporter(isPresented: $state.importing, allowedContentTypes: [.commaSeparatedText]) { selection in
                state.picked(selection)
            }
            .sheet(item: $state.share) { file in LedgerActivitySheet(file: file) }
            .alert(item: $state.removal) { request in
                Alert(
                    title: Text("删除账本 “\(request.name)”？本地数据将被清空。"),
                    primaryButton: .cancel(Text("取消")),
                    secondaryButton: .destructive(Text("确定")) {
                        Task { await model.removeLedger(request, fromSettings: true) }
                    })
            }
    }

    private func row(_ book: Fields) -> some View {
        let created = SearchDay(Date(ms: book["createdAt"]?.millis ?? 0)).text.replacingOccurrences(
            of: "-", with: "/")
        let kind = book["ledgerType"]?.string == "trading" ? "买卖本" : "记账本"
        let currency = LedgerEditor(book).currency
        let hex = book["themeColor"]?.string ?? ""
        return HStack(spacing: 12) {
            Circle().fill(Color(Int(hex.dropFirst(), radix: 16) ?? 0x007aff)).frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(book["name"]?.string ?? "").font(.system(size: 14, weight: .medium))
                Text("创建于 \(created) · \(kind) · 显示 \(currency)").font(.system(size: 10))
                    .foregroundStyle(Color.secondaryInk)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if book.recordID == model.currentLedgerID {
                Text("当前").font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Color.disc, in: RoundedRectangle(cornerRadius: 4)).fixedSize()
            }
            HStack(spacing: 8) {
                action("Download", "导出 CSV") { state.export(book) }
                action("Edit2", "编辑账本") { state.open(book) }
                if books.count > 1 {
                    action("Trash2", "删除账本") {
                        state.removal = LedgerRemoval(ledger: book, transactions: model.input?.rows ?? [])
                    }
                }
            }.foregroundStyle(Color.secondaryInk)
        }.padding(16)
    }

    private func action(_ icon: String, _ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { LedgerIcon(icon, 16).padding(8).contentShape(Rectangle()) }.accessibilityLabel(
            label)
    }
}

struct LedgerActivitySheet: UIViewControllerRepresentable {
    let file: LedgerShareFile
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
