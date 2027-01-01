import LedgerCore
import SwiftUI

struct ImageCacheView: View {
    @Bindable var state: ImageCacheModel

    var body: some View {
        VStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("缓存管理").font(.system(size: 12, weight: .semibold)).tracking(0.6)
                    .foregroundStyle(Color.secondaryInk)
                VStack(spacing: 0) {
                    HStack {
                        Text("已缓存图片").font(.system(size: 14, weight: .medium))
                        Spacer()
                        if state.failed {
                            Button("重试") { Task { await state.load() } }.font(.system(size: 14))
                        } else {
                            Text(state.status?.summary ?? "0 张 (0.00 MB)")
                                .font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                        }
                    }.frame(minHeight: 20).padding(16)
                    Color.disc.frame(height: 1)
                    HStack {
                        Text("缓存容量限制").font(.system(size: 14, weight: .medium))
                        Spacer()
                        limitPicker
                    }.padding(16)
                }.originalCard()
            }
            Button {
                state.askToClear()
            } label: {
                Text("清空图片缓存").font(.system(size: 16, weight: .medium)).foregroundStyle(Color.negative)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.border)).smallShadow()
            }.disabled(state.status == nil || state.saving)
                .alert(item: $state.confirmation) { request in
                    Alert(
                        title: Text("确定清空所有图片缓存吗？下次查看图片需要重新下载。"),
                        primaryButton: .cancel(Text("取消")),
                        secondaryButton: .destructive(Text("确定")) {
                            Task { await state.apply(.clear(request)) }
                        })
                }
        }
    }

    private var limitPicker: some View {
        let selected = state.status?.limit ?? .mb200
        return Menu {
            Picker(
                "缓存容量限制",
                selection: Binding(
                    get: { selected },
                    set: { value in Task { await state.apply(.select(value)) } })
            ) {
                ForEach(ImageCacheLimit.allCases, id: \.self) { item in
                    Text(item.label).tag(item)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Text(selected.label).font(.system(size: 14))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
            }.foregroundStyle(Color.ink).frame(minHeight: 20).padding(8)
                .background(Color.disc, in: RoundedRectangle(cornerRadius: 8))
        }.accessibilityLabel("缓存容量限制").accessibilityValue(selected.label)
            .disabled(state.status == nil || state.saving)
    }
}
