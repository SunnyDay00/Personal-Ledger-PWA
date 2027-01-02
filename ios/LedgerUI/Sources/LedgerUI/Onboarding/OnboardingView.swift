import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct OnboardingView: View {
    @Bindable var state: OnboardingModel
    let safe: EdgeInsets
    let accent = Color(0x007aff)
    let card = RoundedRectangle(cornerRadius: 16)
    @FocusState private var naming: Bool

    var body: some View {
        NavigationStack(path: navigation) {
            page(.intro)
                .navigationDestination(for: OnboardingModel.Screen.self) { screen in
                    page(screen)
                }
        }
        .tint(accent)
        .fileImporter(isPresented: $state.picking, allowedContentTypes: [.json]) { result in
            Task { await state.pick(result) }
        }
        .sheet(item: $state.backup) { backup in
            RestoreOptions(state: state, backup: backup)
        }
    }

    private var navigation: Binding<[OnboardingModel.Screen]> {
        Binding(
            get: { state.screen == .intro ? [] : [state.screen] },
            set: { path in
                if path.isEmpty && state.screen != .intro && !state.busy { state.show(.intro) }
            })
    }

    private func page(_ screen: OnboardingModel.Screen) -> some View {
        GeometryReader { area in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if screen == .intro {
                        intro
                    } else {
                        Button {
                            state.show(.intro)
                        } label: {
                            HStack(spacing: 4) {
                                LedgerIcon("ChevronLeft", 20)
                                Text("返回").font(.system(size: 16))
                            }.frame(minHeight: 24).foregroundStyle(Color.secondaryInk)
                        }.padding(.bottom, screen == .create ? 40 : 24)
                        switch screen {
                        case .create: create
                        case .auth: account
                        case .restore: restore
                        case .intro: EmptyView()
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, max(safe.top, screen == .intro ? 80 : 48))
                .padding(.bottom, max(24, safe.bottom))
                .frame(maxWidth: 384, minHeight: area.size.height, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .disabled(state.busy)
            .background(Color.page)
        }
        // NavigationStack installs a new safe area. The original header already uses safe.top.
        .ignoresSafeArea(.container, edges: .vertical)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var intro: some View {
        VStack(spacing: 0) {
            LedgerIcon("Wallet", 48).foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .background(accent, in: RoundedRectangle(cornerRadius: 32))
                .shadow(color: Color(0x3b82f6).opacity(0.3), radius: 24, y: 18)
                .padding(.bottom, 32)
            Text("个人记账本").font(.system(size: 30, weight: .bold)).frame(minHeight: 36).padding(.bottom, 8)
            Text("轻量、安全、可云同步的个人记账。").font(.system(size: 16))
                .foregroundStyle(Color.secondaryInk).multilineTextAlignment(.center)
                .frame(minHeight: 24).padding(.bottom, 48)
            Spacer(minLength: 0)
            VStack(spacing: 16) {
                primary("创建新账本") { state.show(.create) }
                HStack(spacing: 12) {
                    secondary("登录") { state.show(.auth) }
                    secondary("注册") { state.show(.auth, registering: true) }
                }
                secondary("恢复数据", large: true) { state.show(.restore) }
                Button {
                    state.show(.create)
                } label: {
                    Text("暂不登录，本地使用").font(.system(size: 14)).foregroundStyle(Color.secondaryInk)
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
            }.padding(.bottom, 32)
        }
    }

    @ViewBuilder private var create: some View {
        heading("创建你的第一个账本")
        VStack(alignment: .leading, spacing: 8) {
            Text("账本名称").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk)
                .frame(minHeight: 16).padding(.leading, 4)
            TextField("如：日常开销", text: $state.name)
                .font(.system(size: 18)).frame(minHeight: 28)
                .padding(18).background(Color.panel, in: card)
                .overlay(card.strokeBorder(naming ? accent : Color.clear, lineWidth: 2))
                .smallShadow()
                .accessibilityLabel("账本名称").focused($naming)
                .submitLabel(.done).onSubmit { Task { await state.create() } }
                .onAppear { naming = true }
            if let message = state.createError {
                Text(message).font(.system(size: 12)).foregroundStyle(Color.negative).padding(.leading, 4)
            }
        }.padding(.bottom, 32)
        primary("开始使用") { Task { await state.create() } }
    }

    func heading(_ title: String, bottom: CGFloat = 24) -> some View {
        Text(title).font(.system(size: 24, weight: .bold)).frame(minHeight: 32)
            .padding(.bottom, bottom).accessibilityAddTraits(.isHeader)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(accent, in: card).shadow(color: .black.opacity(0.1), radius: 6, y: 5)
        }.buttonStyle(SetupPressStyle())
    }

    private func secondary(_ title: String, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: large ? 18 : 16, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: large ? 62 : 50)
                .background(Color.panel, in: card)
                .overlay(card.strokeBorder(Color.pair(0xf3f4f6, 0x3f3f46))).smallShadow()
        }.buttonStyle(SetupPressStyle())
    }
}

struct SetupPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
