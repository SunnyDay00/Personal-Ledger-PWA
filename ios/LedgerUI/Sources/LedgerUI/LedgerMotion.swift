import SwiftUI

/// Keep movement local to the control that changed. Values are points, not screen pixels.
enum LedgerMotion {
    static let press = Animation.smooth(duration: 0.085)
    static let release = Animation.spring(duration: 0.24, bounce: 0.20)
    static let selection = Animation.spring(duration: 0.29, bounce: 0.13)
    static let sheet = Animation.spring(duration: 0.35, bounce: 0.05)

    // A fling must actually travel in the intended direction. Ignore vertical
    // scrolls, taps, and a prediction that reverses the motion of the finger.
    static func periodStep(_ travel: CGSize, predicted: CGSize) -> Int? {
        let x = travel.width
        guard abs(x) > abs(travel.height) * 1.6, abs(x) >= 24,
            abs(x) >= 64 || (abs(predicted.width) >= 106 && x.sign == predicted.width.sign)
        else { return nil }
        return x < 0 ? 1 : -1
    }

    static func shouldClose(_ travel: CGSize, predicted: CGSize) -> Bool {
        let y = travel.height
        return y > abs(travel.width) * 1.6 && (y >= 100 || (y >= 46 && predicted.height >= 185))
    }
}

struct LedgerPressStyle: ButtonStyle {
    var scale: CGFloat = 0.95
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduced ? scale : 1)
            .opacity(configuration.isPressed ? 0.74 : 1)
            .animation(
                reduced ? nil : (configuration.isPressed ? LedgerMotion.press : LedgerMotion.release),
                value: configuration.isPressed)
    }
}

/// System glass belongs to controls above the content. Keep bill rows opaque enough
/// to read and use solid controls when transparency or contrast settings demand it.
private struct LedgerGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        if solid || contrast == .increased {
            content.background(Color.panel, in: shape)
                .overlay(shape.strokeBorder(Color.ink.opacity(contrast == .increased ? 0.42 : 0.12)))
        } else {
            content.glassEffect(interactive && !reduced ? .regular.interactive() : .regular, in: shape)
        }
    }
}

extension View {
    func ledgerGlass<S: InsettableShape>(in shape: S, interactive: Bool = true) -> some View {
        modifier(LedgerGlass(shape: shape, interactive: interactive))
    }
}

/// Track a single swipe only over the period controls and summary, never the
/// transaction list. SwiftUI resets the offset on cancellation or interruption.
struct PeriodSwipe: ViewModifier {
    let model: LedgerHomeModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState(resetTransaction: Transaction(animation: LedgerMotion.selection)) private var drag: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: reduced ? 0 : drag)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .global)
                    .updating($drag) { value, offset, _ in
                        let d = value.translation
                        guard !reduced, abs(d.width) > abs(d.height) * 1.6 else { return }
                        offset = 18 * d.width / (abs(d.width) + 56)
                    }
                    .onEnded { value in
                        guard
                            let step = LedgerMotion.periodStep(
                                value.translation, predicted: value.predictedEndTranslation)
                        else { return }
                        model.stepPeriod(step)
                    })
    }
}
