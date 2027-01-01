import Foundation
import LedgerCore

struct LedgerAppearance: Equatable, Sendable {
    enum Mode: String, CaseIterable, Sendable {
        case auto, light, dark
        var title: String {
            switch self {
            case .auto: "自动"
            case .light: "浅色"
            case .dark: "深色"
            }
        }
        var summary: String { self == .auto ? "跟随系统" : title }
    }

    enum Change: Sendable {
        case mode(Mode)
        case color(String)
        case height(Int)
        case columns(Int)
        case contrast(Bool)
        case haptics(Bool)
        case strength(Int)
        case sound(Bool)
    }

    let mode: Mode
    let selectedColor: String
    let layout: EntryLayout
    let haptics: Bool
    let strength: Int
    let sound: Bool

    init(_ settings: Fields) {
        mode = settings["themeMode"]?.string.flatMap(Mode.init(rawValue:)) ?? .auto
        // DEFAULT_SETTINGS supplies blue only for an absent field. An explicit empty value follows the book.
        selectedColor = (settings["customThemeColor"] ?? .string("#007AFF")).string ?? ""
        layout = EntryLayout(settings)
        haptics = settings["enableHaptics"]?.flag != false
        let level = Int(settings["hapticStrength"]?.millis ?? 2)
        strength = (1...3).contains(level) ? level : 2
        sound = settings["enableSound"]?.flag != false
    }

    /// Patch only the selected option; never write the full settings snapshot back.
    func patch(_ change: Change) -> Fields {
        switch change {
        case .mode(let value):
            guard value != mode else { return [:] }
            return ["themeMode": .string(value.rawValue)]
        case .color(let value):
            guard LedgerEditor.themes.contains(value), value != selectedColor else { return [:] }
            return ["customThemeColor": .string(value)]
        case .height(let value):
            guard EntryLayout.heights.contains(value), value != layout.height else { return [:] }
            return ["keypadHeight": .number(Decimal(value))]
        case .columns(let value):
            guard EntryLayout.counts.contains(value), value != layout.columns else { return [:] }
            return ["categoryRows": .number(Decimal(value))]
        case .contrast(let value):
            guard value != layout.highContrast else { return [:] }
            return ["fontContrast": .string(value ? "high" : "normal")]
        case .haptics(let value):
            guard value != haptics else { return [:] }
            return ["enableHaptics": .bool(value), "hapticStrength": .number(Decimal(value ? strength : 2))]
        case .strength(let value):
            guard haptics, (1...3).contains(value), strength != value else { return [:] }
            return ["hapticStrength": .number(Decimal(value))]
        case .sound(let value):
            guard value != sound else { return [:] }
            return ["enableSound": .bool(value)]
        }
    }
}
