import SwiftUI
import UIKit

struct NativeBottomBar: UIViewRepresentable {
    let model: LedgerHomeModel
    let selectedTab: LedgerTab
    let assistant: Bool
    let trading: Bool
    let visible: Bool
    let themeMode: String
    let tint: UIColor

    final class Coordinator {
        weak var model: LedgerHomeModel?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let bar = NativeBottomBarView { [weak coordinator = context.coordinator] action in
            guard let model = coordinator?.model else { return }
            switch action["type"] as? String {
            case "tab":
                guard let tab = LedgerTab(rawValue: action["tab"] as? String ?? "") else { return }
                model.select(tab)
            case "statsMode":
                model.selectAssistant(action["mode"] as? String == "ai")
            case "add":
                if let type = LedgerEntryType(rawValue: action["transactionType"] as? String ?? "") {
                    model.play(.success, haptic: .light)
                    model.overlay = .add(type)
                }
            default: break
            }
        }
        bar.isHidden = true
        return bar
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.model = model
        guard let bar = uiView as? NativeBottomBarView else { return }
        let options = NativeBottomBarOptions(selectedTab: selectedTab.rawValue, statsMode: assistant ? "ai" : "stats",
            trading: trading, themeMode: themeMode, tintColor: tint)
        UIView.performWithoutAnimation {
            bar.update(options)
            bar.isHidden = !visible
        }
    }
}

private struct NativeBottomBarOptions {
    let selectedTab: String
    let statsMode: String
    let trading: Bool
    let themeMode: String
    let tintColor: UIColor
}

// Original UIKit implementation, copied verbatim from 983da94. Keep its button and glass identities stable.
@available(iOS 26.0, *)
private final class NativeBottomBarView: UIView {
    private let glassView: UIVisualEffectView
    private let homeButton = UIButton(type: .system)
    private let statsButton = UIButton(type: .system)
    private let addButton = UIButton(type: .system)
    private let ledgersButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)
    private let onAction: ([String: Any]) -> Void
    private var previousOptions: NativeBottomBarOptions?

    init(onAction: @escaping ([String: Any]) -> Void) {
        let glassEffect = UIGlassEffect(style: .regular)
        glassEffect.isInteractive = false
        glassView = UIVisualEffectView(effect: glassEffect)
        self.onAction = onAction
        super.init(frame: .zero)

        backgroundColor = .clear
        layer.cornerRadius = 32
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowRadius = 12
        layer.shadowOpacity = 0.12
        // Describe the material's real shape, rather than only clipping its layer.
        // Keep container interaction off: the buttons own presses and menus.
        glassView.cornerConfiguration = .capsule()
        glassView.clipsToBounds = true
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let addSlot = UIView()
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addSlot.addSubview(addButton)
        NSLayoutConstraint.activate([
            addButton.centerXAnchor.constraint(equalTo: addSlot.centerXAnchor),
            addButton.centerYAnchor.constraint(equalTo: addSlot.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 48),
            addButton.heightAnchor.constraint(equalToConstant: 48)
        ])

        let stack = UIStackView(arrangedSubviews: [homeButton, statsButton, addSlot, ledgersButton, settingsButton])
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: glassView.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor, constant: -4)
        ])

        for (button, tab) in [(homeButton, "home"), (statsButton, "stats"), (ledgersButton, "ledgers"), (settingsButton, "settings")] {
            button.accessibilityIdentifier = "native-bottom-bar-\(tab)"
            button.addAction(UIAction { [weak self] _ in
                self?.onAction(["type": "tab", "tab": tab])
            }, for: .touchUpInside)
        }
        // UIKit owns gesture arbitration: a long press opens the menu without also switching tabs.
        statsButton.showsMenuAsPrimaryAction = false
        statsButton.accessibilityHint = "轻点打开，长按切换统计或 AI 助手"
        addButton.showsMenuAsPrimaryAction = true
        addButton.accessibilityIdentifier = "native-bottom-bar-add"
        var addConfiguration = UIButton.Configuration.plain()
        addConfiguration.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold))
        addConfiguration.baseForegroundColor = .white
        addConfiguration.background.backgroundColor = .systemGreen
        addConfiguration.cornerStyle = .capsule
        addButton.configuration = addConfiguration
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(_ options: NativeBottomBarOptions) {
        let previous = previousOptions
        previousOptions = options
        if let previous = previous,
           previous.selectedTab == options.selectedTab,
           previous.statsMode == options.statsMode,
           previous.trading == options.trading,
           previous.themeMode == options.themeMode,
           previous.tintColor.isEqual(options.tintColor) {
            return
        }

        if previous?.themeMode != options.themeMode {
            switch options.themeMode {
            case "light": overrideUserInterfaceStyle = .light
            case "dark": overrideUserInterfaceStyle = .dark
            default: overrideUserInterfaceStyle = .unspecified
            }
        }
        let tintChanged = previous?.tintColor.isEqual(options.tintColor) != true
        if tintChanged {
            tintColor = options.tintColor
        }

        if tintChanged || (previous?.selectedTab == "home") != (options.selectedTab == "home") {
            configureNavigationButton(homeButton, title: "首页", image: "house", selected: options.selectedTab == "home", tint: options.tintColor)
        }
        if tintChanged || previous?.statsMode != options.statsMode || (previous?.selectedTab == "stats") != (options.selectedTab == "stats") {
            configureNavigationButton(
                statsButton,
                title: options.statsMode == "ai" ? "AI" : "统计",
                image: options.statsMode == "ai" ? "sparkles" : "chart.bar",
                selected: options.selectedTab == "stats",
                tint: options.tintColor
            )
        }
        if tintChanged || (previous?.selectedTab == "ledgers") != (options.selectedTab == "ledgers") {
            configureNavigationButton(ledgersButton, title: "账本", image: "books.vertical", selected: options.selectedTab == "ledgers", tint: options.tintColor)
        }
        if tintChanged || (previous?.selectedTab == "settings") != (options.selectedTab == "settings") {
            configureNavigationButton(settingsButton, title: "设置", image: "gearshape", selected: options.selectedTab == "settings", tint: options.tintColor)
        }

        if previous?.statsMode != options.statsMode {
            statsButton.menu = UIMenu(children: [
                UIAction(title: "统计", image: UIImage(systemName: "chart.bar"), state: options.statsMode == "stats" ? .on : .off) { [weak self] _ in
                    self?.onAction(["type": "statsMode", "mode": "stats"])
                },
                UIAction(title: "AI 助手", image: UIImage(systemName: "sparkles"), state: options.statsMode == "ai" ? .on : .off) { [weak self] _ in
                    self?.onAction(["type": "statsMode", "mode": "ai"])
                }
            ])
        }
        if previous?.trading != options.trading {
            addButton.accessibilityLabel = options.trading ? "添加交易" : "添加账目"
            addButton.menu = UIMenu(children: [
                UIAction(title: options.trading ? "添加买入" : "添加支出", image: UIImage(systemName: "arrow.up.circle")) { [weak self] _ in
                    self?.onAction(["type": "add", "transactionType": "expense"])
                },
                UIAction(title: options.trading ? "添加卖出" : "添加收入", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
                    self?.onAction(["type": "add", "transactionType": "income"])
                }
            ])
        }
    }

    private func configureNavigationButton(_ button: UIButton, title: String, image: String, selected: Bool, tint: UIColor) {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image = UIImage(systemName: selected ? "\(image).fill" : image)
            ?? UIImage(systemName: image)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 21, weight: .medium)
        configuration.imagePlacement = .top
        configuration.imagePadding = 3
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0)
        configuration.baseForegroundColor = selected ? tint : .secondaryLabel
        configuration.background.backgroundColor = selected ? tint.withAlphaComponent(0.12) : .clear
        configuration.cornerStyle = .capsule
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var updated = attributes
            updated.font = UIFont.systemFont(ofSize: 10, weight: .semibold)
            return updated
        }
        button.configuration = configuration
        button.isSelected = selected
        button.accessibilityLabel = title
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]
    }
}
