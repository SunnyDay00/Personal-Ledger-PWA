import Foundation

/// Input rules for the 7.7.1 four-row keypad. Store plain digits, never the
/// thousands separators or the display glyphs for multiply and divide.
public struct EntryAmount: Sendable, Equatable {
    public enum Failure: Error, LocalizedError, Equatable {
        case invalid, divisionByZero
        public var errorDescription: String? {
            self == .divisionByZero ? "除数不能为 0" : "请输入有效金额"
        }
    }

    private static let symbols = "+-*/"
    public private(set) var raw: String

    public init(_ initial: Decimal = 0) {
        raw = NSDecimalNumber(decimal: initial).stringValue
    }

    public var isFormula: Bool { raw.contains { Self.symbols.contains($0) } }

    public var display: String {
        if isFormula {
            return raw.replacingOccurrences(of: "*", with: "×").replacingOccurrences(of: "/", with: "÷")
        }
        let whole = raw.prefix(while: { $0 != "." })
        var text = ""
        for (index, digit) in whole.enumerated() {
            if index > 0 && (whole.count - index).isMultiple(of: 3) { text += "," }
            text.append(digit)
        }
        return text + String(raw.dropFirst(whole.count))
    }

    public mutating func press(_ key: String) {
        if key == "backspace" {
            raw = raw.count > 1 ? String(raw.dropLast()) : "0"
            return
        }
        guard key.count == 1, let ch = key.first else { return }
        let last =
            raw.split(omittingEmptySubsequences: false, whereSeparator: { Self.symbols.contains($0) }).last ?? ""
        if ch == "." {
            if !last.contains(".") { raw += last.isEmpty ? "0." : "." }
        } else if Self.symbols.contains(ch) {
            guard raw != "0" else { return }
            if last.isEmpty { raw.removeLast() }
            raw.append(ch)
        } else if ch.isASCII && ch.isNumber {
            if last == "0" { raw.removeLast() }
            raw.append(ch)
        }
    }

    public static func numberKey(_ key: String, in text: String, integer: Bool) -> String {
        if key == "backspace" { return String(text.dropLast()) }
        if key == "." && !integer && !text.contains(".") { return text.isEmpty ? "0." : text + "." }
        guard key.count == 1, let ch = key.first, ch.isASCII, ch.isNumber else { return text }
        return text == "0" ? key : text + key
    }

    public func result() throws -> Decimal { try Self.evaluate(raw) }

    /// Accumulate products before addition. No arbitrary code evaluation, no
    /// rounding of intermediate terms or truncation of fractional input.
    public static func evaluate(_ expression: String) throws -> Decimal {
        let text = expression.filter { !$0.isWhitespace }
        var token = ""
        var operation: Character = "+"
        var sum = Decimal.zero
        var term = Decimal.zero
        for ch in text + "+" {
            if ch.isASCII && ch.isNumber || ch == "." {
                if ch == "." && (token.isEmpty || token.contains(".")) { throw Failure.invalid }
                token.append(ch)
                continue
            }
            guard symbols.contains(ch), !token.isEmpty, token.last != ".",
                let value = Decimal(string: token, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN
            else { throw Failure.invalid }
            switch operation {
            case "+", "-":
                sum += term
                term = operation == "+" ? value : -value
            case "*": term *= value
            case "/":
                guard value != 0 else { throw Failure.divisionByZero }
                term /= value
            default: throw Failure.invalid
            }
            guard !term.isNaN, !sum.isNaN else { throw Failure.invalid }
            token = ""
            operation = ch
        }
        let total = sum + term
        guard !total.isNaN else { throw Failure.invalid }
        // Math.round ties go toward positive infinity in the legacy calculator.
        if total < 0 {
            var hundredths = total * 100 + Decimal(5) / 10
            var integral = Decimal.zero
            NSDecimalRound(&integral, &hundredths, 0, .down)
            return integral / 100
        }
        return LedgerMath.rounded(total)
    }
}
