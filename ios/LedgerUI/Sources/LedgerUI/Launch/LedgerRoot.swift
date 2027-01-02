import LedgerCore
import SwiftUI

public struct LedgerRoot: View {
    private let launch: LedgerLaunch

    public init(launch: LedgerLaunch) { self.launch = launch }

    public var body: some View {
        Group {
            switch launch.phase {
            case .ready(let home):
                LedgerShell(model: home)
            case .waiting, .checking:
                ZStack {
                    Color.page.ignoresSafeArea()
                    ProgressView("正在打开账本…")
                }
            case .stopped(let message):
                NavigationStack {
                    List {
                        Section { Text(message) }
                        Section {
                            Button("重新检查") { Task { await launch.inspect() } }
                        }
                    }.navigationTitle("暂时无法打开账本")
                }
            }
        }
        .task { await launch.startIfNeeded() }
    }
}
