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
            case "scrub":
                HomeFeedback.vibrate(.light, settings: model.settings)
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
        let options = NativeBottomBarOptions(
            selectedTab: selectedTab.rawValue, statsMode: assistant ? "ai" : "stats",
            trading: trading, themeMode: themeMode, tintColor: tint)
        if !visible { bar.cancelTracking() }
        bar.update(options)
        bar.isHidden = !visible
    }
}

struct NativeBottomBarOptions {
    var selectedTab: String
    let statsMode: String
    let trading: Bool
    let themeMode: String
    let tintColor: UIColor
}

/// Geometry matches the original five equal slots inset eight points on each side.
/// The green action is a menu, never a navigation destination.
struct LedgerTabRail {
    let width: CGFloat
    let reversed: Bool
    private static let tabs: [LedgerTab?] = [.home, .stats, nil, .ledgers, .settings]
    var pitch: CGFloat { max(0, width - 16) / 5 }

    func center(_ tab: LedgerTab) -> CGFloat {
        let i = Self.tabs.firstIndex(of: tab) ?? 0
        return 8 + (CGFloat(reversed ? 4 - i : i) + 0.5) * pitch
    }

    func position(_ x: CGFloat) -> CGFloat {
        min(width - 8 - pitch / 2, max(8 + pitch / 2, x))
    }

    func target(_ point: CGPoint) -> LedgerTab? {
        guard pitch > 0, point.x.isFinite, point.x >= -16, point.x <= width + 16,
            (-18...82).contains(point.y)
        else { return nil }
        let slot = min(4, max(0, Int((position(point.x) - 8) / pitch)))
        return Self.tabs[reversed ? 4 - slot : slot]
    }
}

@available(iOS 26.0, *)
final class NativeBottomBarView: UIView, UIGestureRecognizerDelegate {
    private let glassView: UIVisualEffectView
    private let homeButton = UIButton(type: .system)
    private let statsButton = UIButton(type: .system)
    private let addButton = UIButton(type: .system)
    private let ledgersButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)
    private let onAction: ([String: Any]) -> Void
    private var previousOptions: NativeBottomBarOptions?
    private let lens = UIVisualEffectView(effect: nil)
    private let pan = UIPanGestureRecognizer()
    private var rail: LedgerTabRail {
        LedgerTabRail(width: bounds.width, reversed: effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
    private var selected: LedgerTab {
        previousOptions.flatMap { LedgerTab(rawValue: $0.selectedTab) } ?? .home
    }
    private var tracking = false
    private var hovered: LedgerTab?
    private var lastWidth: CGFloat = 0
    private var lastDirection: UIUserInterfaceLayoutDirection?
    private var motionAllowed: Bool { !UIAccessibility.isReduceMotionEnabled }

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
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        lens.accessibilityIdentifier = "native-bottom-bar-lens"
        lens.isUserInteractionEnabled = false
        lens.accessibilityElementsHidden = true
        lens.cornerConfiguration = .capsule()
        lens.clipsToBounds = true
        glassView.contentView.addSubview(lens)
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesEnded = false
        pan.delegate = self
        pan.addTarget(self, action: #selector(trackPan(_:)))
        addGestureRecognizer(pan)

        let addSlot = UIView()
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addSlot.addSubview(addButton)
        NSLayoutConstraint.activate([
            addButton.centerXAnchor.constraint(equalTo: addSlot.centerXAnchor),
            addButton.centerYAnchor.constraint(equalTo: addSlot.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 48),
            addButton.heightAnchor.constraint(equalToConstant: 48),
        ])

        let stack = UIStackView(arrangedSubviews: [
            homeButton, statsButton, addSlot, ledgersButton, settingsButton,
        ])
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: glassView.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor, constant: -4),
        ])

        for (button, tab) in [
            (homeButton, "home"), (statsButton, "stats"), (ledgersButton, "ledgers"), (settingsButton, "settings"),
        ] {
            button.accessibilityIdentifier = "native-bottom-bar-\(tab)"
            button.addAction(
                UIAction { [weak self] _ in
                    self?.commit(tab)
                }, for: .touchUpInside)
        }
        // UIKit owns gesture arbitration: a long press opens the menu without also switching tabs.
        statsButton.showsMenuAsPrimaryAction = false
        statsButton.accessibilityHint = "轻点打开，长按切换统计或 AI 助手"
        addButton.showsMenuAsPrimaryAction = true
        addButton.accessibilityIdentifier = "native-bottom-bar-add"
        var addConfiguration = UIButton.Configuration.plain()
        addConfiguration.image = UIImage(
            systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold))
        addConfiguration.baseForegroundColor = .white
        addConfiguration.background.backgroundColor = .systemGreen
        addConfiguration.cornerStyle = .capsule
        addButton.configuration = addConfiguration
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if lastWidth != bounds.width || lastDirection != effectiveUserInterfaceLayoutDirection {
            lastWidth = bounds.width
            lastDirection = effectiveUserInterfaceLayoutDirection
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
            cancelTracking()
            settle(on: selected, animated: false)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelTracking() }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === pan else { return true }
        // Do not compete with the primary-action menu, even on a very narrow screen.
        if let hit = touch.view, hit.isDescendant(of: addButton) || hit === addButton { return false }
        return rail.target(touch.location(in: self)) != nil
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === pan else { return super.gestureRecognizerShouldBegin(gesture) }
        let speed = pan.velocity(in: self)
        return !isHidden && abs(speed.x) > abs(speed.y) * 1.15
    }

    @objc private func trackPan(_ gesture: UIPanGestureRecognizer) {
        track(gesture.state, at: gesture.location(in: self), velocity: gesture.velocity(in: self).x)
    }

    // Only the local material and tint follow the finger. The active page, its
    // scroll position and its tasks do not change until a valid drop.
    func track(_ phase: UIGestureRecognizer.State, at point: CGPoint, velocity: CGFloat) {
        switch phase {
        case .began:
            guard !isHidden, rail.pitch > 0 else { return }
            tracking = true
            hovered = selected
            lens.layer.removeAllAnimations()
            if !UIAccessibility.isReduceTransparencyEnabled {
                let glass = UIGlassEffect(style: .regular)
                glass.tintColor = tintColor.withAlphaComponent(0.11)
                lens.effect = glass
            }
            fallthrough
        case .changed:
            guard tracking else { return }
            let target = rail.target(point)
            if target != hovered {
                hovered = target
                showPreview(target)
                if target != nil { onAction(["type": "scrub"]) }
            }
            let stretch = motionAllowed ? min(0.16, abs(velocity) / 10500) : 0
            // Pass beneath the plus button without tinting or triggering it.
            let gap = abs(point.x - bounds.midX) / rail.pitch
            let scale = motionAllowed ? min(1, 0.52 + gap * 0.72) : 1
            let size = CGSize(
                width: rail.pitch * (1 + stretch) * scale,
                height: (motionAllowed ? 60 : 56) * scale)
            UIView.performWithoutAnimation {
                lens.bounds.size = size
                lens.center = CGPoint(x: rail.position(point.x), y: bounds.midY)
            }
        case .ended:
            guard tracking else { return }
            let choice = rail.target(point)
            finish(on: choice ?? selected)
            if let choice { commit(choice.rawValue) }
        case .failed, .cancelled:
            cancelTracking()
        default: break
        }
    }

    // Start the lens in the same UIKit event as the tap or drop. The next
    // SwiftUI update carries the same selection, so it won't restart the spring.
    private func commit(_ tab: String) {
        guard !tracking, var options = previousOptions, options.selectedTab != tab else { return }
        options.selectedTab = tab
        update(options)
        onAction(["type": "tab", "tab": tab])
    }

    func cancelTracking() {
        if tracking { finish(on: selected) }
    }

    private func finish(on tab: LedgerTab) {
        tracking = false
        hovered = nil
        showPreview(tab)
        settle(on: tab, animated: true)
    }

    private func showPreview(_ tab: LedgerTab?) {
        UIView.performWithoutAnimation {
            for (button, key) in [
                (homeButton, LedgerTab.home), (statsButton, .stats),
                (ledgersButton, .ledgers), (settingsButton, .settings),
            ] {
                var config = button.configuration
                config?.baseForegroundColor = key == tab ? tintColor : .secondaryLabel
                button.configuration = config
            }
        }
    }

    private func settle(on tab: LedgerTab, animated: Bool) {
        let goal = CGPoint(x: rail.center(tab), y: bounds.midY)
        let size = CGSize(width: rail.pitch, height: 56)
        let animate = animated && motionAllowed && window != nil && !isHidden
        if !animate { lens.layer.removeAllAnimations() }
        if animate && lens.center == goal && lens.bounds.size == size && lens.effect == nil { return }
        UIView.animate(
            withDuration: animate ? 0.36 : 0, delay: 0,
            usingSpringWithDamping: 0.83, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.lens.effect = nil
            self.lens.bounds.size = size
            self.lens.center = goal
        }
    }

    func update(_ options: NativeBottomBarOptions) {
        let previous = previousOptions
        previousOptions = options
        if let previous = previous,
            previous.selectedTab == options.selectedTab,
            previous.statsMode == options.statsMode,
            previous.trading == options.trading,
            previous.themeMode == options.themeMode,
            previous.tintColor.isEqual(options.tintColor)
        {
            return
        }

        if previous?.selectedTab != options.selectedTab {
            if tracking { cancelTracking() }
            settle(on: selected, animated: previous != nil)
        }
        UIView.performWithoutAnimation {
            updateButtons(options, previous: previous)
        }
    }

    private func updateButtons(_ options: NativeBottomBarOptions, previous: NativeBottomBarOptions?) {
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
            lens.contentView.backgroundColor = options.tintColor.withAlphaComponent(0.12)
        }

        if tintChanged || (previous?.selectedTab == "home") != (options.selectedTab == "home") {
            configureNavigationButton(
                homeButton, title: "首页", image: "house", selected: options.selectedTab == "home",
                tint: options.tintColor)
        }
        if tintChanged || previous?.statsMode != options.statsMode
            || (previous?.selectedTab == "stats") != (options.selectedTab == "stats")
        {
            configureNavigationButton(
                statsButton,
                title: options.statsMode == "ai" ? "AI" : "统计",
                image: options.statsMode == "ai" ? "sparkles" : "chart.bar",
                selected: options.selectedTab == "stats",
                tint: options.tintColor
            )
        }
        if tintChanged || (previous?.selectedTab == "ledgers") != (options.selectedTab == "ledgers") {
            configureNavigationButton(
                ledgersButton, title: "账本", image: "books.vertical", selected: options.selectedTab == "ledgers",
                tint: options.tintColor)
        }
        if tintChanged || (previous?.selectedTab == "settings") != (options.selectedTab == "settings") {
            configureNavigationButton(
                settingsButton, title: "设置", image: "gearshape", selected: options.selectedTab == "settings",
                tint: options.tintColor)
        }

        if previous?.statsMode != options.statsMode {
            statsButton.menu = UIMenu(children: [
                UIAction(
                    title: "统计", image: UIImage(systemName: "chart.bar"),
                    state: options.statsMode == "stats" ? .on : .off
                ) { [weak self] _ in
                    self?.onAction(["type": "statsMode", "mode": "stats"])
                },
                UIAction(
                    title: "AI 助手", image: UIImage(systemName: "sparkles"),
                    state: options.statsMode == "ai" ? .on : .off
                ) { [weak self] _ in
                    self?.onAction(["type": "statsMode", "mode": "ai"])
                },
            ])
        }
        if previous?.trading != options.trading {
            addButton.accessibilityLabel = options.trading ? "添加交易" : "添加账目"
            addButton.menu = UIMenu(children: [
                UIAction(title: options.trading ? "添加买入" : "添加支出", image: UIImage(systemName: "arrow.up.circle")) {
                    [weak self] _ in
                    self?.onAction(["type": "add", "transactionType": "expense"])
                },
                UIAction(title: options.trading ? "添加卖出" : "添加收入", image: UIImage(systemName: "arrow.down.circle"))
                { [weak self] _ in
                    self?.onAction(["type": "add", "transactionType": "income"])
                },
            ])
        }
    }

    private func configureNavigationButton(
        _ button: UIButton, title: String, image: String, selected: Bool, tint: UIColor
    ) {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image =
            UIImage(systemName: selected ? "\(image).fill" : image)
            ?? UIImage(systemName: image)
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: 21, weight: .medium)
        configuration.imagePlacement = .top
        configuration.imagePadding = 3
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0)
        configuration.baseForegroundColor = selected ? tint : .secondaryLabel
        configuration.background.backgroundColor = .clear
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
