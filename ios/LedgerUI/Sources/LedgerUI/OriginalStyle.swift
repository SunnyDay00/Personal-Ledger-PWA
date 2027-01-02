import SwiftUI
import UIKit

extension UIColor {
    convenience init(rgb: Int) {
        self.init(
            red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

extension Color {
    init(_ rgb: Int) { self.init(uiColor: UIColor(rgb: rgb)) }

    static func pair(_ light: Int, _ dark: Int) -> Self {
        Color(uiColor: UIColor { traits in UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light) })
    }

    static let page = pair(0xf2f2f7, 0x000000)
    static let ink = pair(0x000000, 0xffffff)
    static let secondaryInk = pair(0x8e8e93, 0x98989d)
    static let card = pair(0xffffff, 0x18181b)
    static let panel = pair(0xffffff, 0x27272a)
    static let active = pair(0xffffff, 0x3f3f46)
    static let segment = pair(0xe5e7eb, 0x27272a).opacity(0.5)
    static let disc = pair(0xf3f4f6, 0x27272a)
    static let unchecked = pair(0xd1d5db, 0x52525b)
    static let positive = Color(0x22c55e)
    static let negative = Color(0xef4444)
    static let warning = Color(0xfb923c)
    static let border = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(rgb: 0x545458).withAlphaComponent(0.35)
                : UIColor(rgb: 0x3c3c43).withAlphaComponent(0.10)
        })

    static func profit(_ value: Decimal, zero: Color) -> Color {
        value > 0 ? .positive : (value < 0 ? .negative : zero)
    }
}

extension View {
    func smallShadow() -> some View {
        shadow(color: .black.opacity(0.05), radius: 1, x: 0, y: 1)
    }

    func originalCard(border: Color = .border) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .circular)
        return padding(1).background(Color.card, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1)).smallShadow()
    }
}

/// Original Lucide coordinates in a 24 × 24 view box, including legacy aliases.
/// Arc segments are converted to cubic curves ahead of time. No WebKit renderer.
struct LedgerIcon: View {
    let name: String
    let size: CGFloat
    let stroke: CGFloat

    init(_ name: String, _ size: CGFloat, stroke: CGFloat = 2) {
        self.name = name
        self.size = size
        self.stroke = stroke
    }

    private struct Part: Decodable {
        let filled: Bool
        let commands: [[CGFloat]]

        var path: Path {
            var path = Path()
            for c in commands {
                func point(_ start: Int) -> CGPoint { CGPoint(x: c[start], y: c[start + 1]) }
                switch c[0] {
                case 0: path.move(to: point(1))
                case 1: path.addLine(to: point(1))
                case 2: path.addQuadCurve(to: point(3), control: point(1))
                case 3: path.addCurve(to: point(5), control1: point(1), control2: point(3))
                default: path.closeSubpath()
                }
            }
            return path
        }
    }

    private static let icons: [String: [(path: Path, filled: Bool)]] = {
        guard let url = Bundle.module.url(forResource: "Lucide", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let values = try? JSONDecoder().decode([String: [Part]].self, from: data)
        else {
            assertionFailure("缺少原版图标资源")
            return [:]
        }
        return values.mapValues { $0.map { ($0.path, $0.filled) } }
    }()

    var body: some View {
        let parts = Self.icons[name] ?? Self.icons["HelpCircle"] ?? []
        let width = stroke
        Canvas { context, bounds in
            context.scaleBy(x: bounds.width / 24, y: bounds.height / 24)
            for part in parts {
                if part.filled { context.fill(part.path, with: .foreground) }
                context.stroke(
                    part.path, with: .foreground,
                    style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Let SwiftUI interpolate a transform on the original glyph. Do not
/// reconstruct the icon from a per-frame timeline while a transfer runs.
private struct LedgerActivityRotation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var turning = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(turning ? 360 : 0))
            .onChange(of: scene == .active && !reduced, initial: true) { _, active in
                if active {
                    withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
                        turning = true
                    }
                } else {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { turning = false }
                }
            }
            .onDisappear { turning = false }
    }
}

extension View {
    func ledgerActivityRotation() -> some View {
        modifier(LedgerActivityRotation())
    }
}
