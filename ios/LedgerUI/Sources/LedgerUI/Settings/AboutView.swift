import LedgerCore
import SwiftUI

extension SettingsView {
    var aboutSettings: some View {
        let history = LedgerRelease.history
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                LedgerIcon("Wallet", 40).foregroundStyle(.white)
                    .frame(width: 80, height: 80)
                    .background(Color(uiColor: model.tint), in: RoundedRectangle(cornerRadius: 24))
                    .shadow(color: Color(0x3b82f6).opacity(0.2), radius: 14, y: 10)
                    .padding(.bottom, 16)
                Text("个人记账本").font(.system(size: 20, weight: .bold)).frame(minHeight: 28).padding(.bottom, 4)
            }.padding(.vertical, 32)
            group("更新日志") {
                ForEach(history, id: \.version) { release in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("v\(release.version)").font(.system(size: 14, weight: .bold))
                            Spacer()
                            Text(release.date).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                        }.frame(minHeight: 20)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(release.content.indices, id: \.self) { index in
                                Text("•  \(release.content[index])").fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                            }
                        }.font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    }.padding(16)
                    if release.version != history.last?.version { Color.disc.frame(height: 1) }
                }
                if history.isEmpty {
                    Text("无法读取更新日志").font(.system(size: 12)).foregroundStyle(Color.secondaryInk).padding(16)
                }
            }
        }
    }
}
