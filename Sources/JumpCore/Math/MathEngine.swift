import Foundation

public enum MathToken: Hashable, Sendable {
    case number(String)
    case identifier(String)
    case plus
    case minus
    case multiply
    case divide
    case modulo
    case power
    case leftParen
    case rightParen
}

public enum MathBinaryOperator: Hashable, Sendable {
    case add
    case subtract
    case multiply
    case divide
    case modulo
    case power
}

public indirect enum MathExpression: Hashable, Sendable {
    case number(String)
    case constant(String)
    case unaryPlus(MathExpression)
    case unaryMinus(MathExpression)
    case binary(MathBinaryOperator, MathExpression, MathExpression)
    case call(String, MathExpression)

    /// True when the tree contains an operator, implicit multiply, or function call.
    /// A bare number or constant does not trigger inline math.
    public var containsOperatorOrCall: Bool {
        switch self {
        case .number, .constant:
            false
        case .unaryPlus, .unaryMinus, .binary, .call:
            true
        }
    }
}

public struct MathNumber: Hashable, Sendable {
    public let rawValue: String
    public let formattedValue: String

    public init(rawValue: String, formattedValue: String) {
        self.rawValue = rawValue
        self.formattedValue = formattedValue
    }
}

public struct MathEvaluation: Hashable, Sendable {
    public let expression: String
    public let formattedValue: String
    public let rawValue: String

    public init(expression: String, formattedValue: String, rawValue: String) {
        self.expression = expression
        self.formattedValue = formattedValue
        self.rawValue = rawValue
    }
}

public enum MathTokenizer: Sendable {
    public static func tokenize(_ input: String) -> [MathToken]? {
        var tokens: [MathToken] = []
        var index = input.startIndex
        while index < input.endIndex {
            let character = input[index]
            if character.isWhitespace {
                index = input.index(after: index)
                continue
            }
            switch character {
            case "+":
                tokens.append(.plus)
                index = input.index(after: index)
            case "-":
                tokens.append(.minus)
                index = input.index(after: index)
            case "*":
                tokens.append(.multiply)
                index = input.index(after: index)
            case "/":
                tokens.append(.divide)
                index = input.index(after: index)
            case "%":
                tokens.append(.modulo)
                index = input.index(after: index)
            case "^":
                tokens.append(.power)
                index = input.index(after: index)
            case "(":
                tokens.append(.leftParen)
                index = input.index(after: index)
            case ")":
                tokens.append(.rightParen)
                index = input.index(after: index)
            default:
                if isASCIIDigit(character) || character == "." {
                    guard let scanned = scanNumber(input, from: index) else { return nil }
                    tokens.append(.number(scanned.lexeme))
                    index = scanned.end
                } else if isIdentifierStart(character) {
                    let scanned = scanIdentifier(input, from: index)
                    tokens.append(.identifier(scanned.lexeme))
                    index = scanned.end
                } else {
                    return nil
                }
            }
        }
        return tokens
    }

    private static func scanNumber(_ input: String, from start: String.Index) -> (lexeme: String, end: String.Index)? {
        var index = start
        if input[index] == "." {
            let next = input.index(after: index)
            guard next < input.endIndex, isASCIIDigit(input[next]) else { return nil }
            index = next
            index = consumeDigits(input, from: index)
            if let exponentEnd = consumeExponentIfPresent(input, from: index) {
                index = exponentEnd
            }
            return (String(input[start..<index]), index)
        }

        guard isASCIIDigit(input[index]) else { return nil }
        var groupLength = 0
        while index < input.endIndex, isASCIIDigit(input[index]) {
            groupLength += 1
            index = input.index(after: index)
        }
        if index < input.endIndex, input[index] == "," {
            if groupLength < 1 || groupLength > 3 { return nil }
            while index < input.endIndex, input[index] == "," {
                index = input.index(after: index)
                var digits = 0
                while index < input.endIndex, isASCIIDigit(input[index]) {
                    digits += 1
                    index = input.index(after: index)
                }
                if digits != 3 { return nil }
            }
        }
        if index < input.endIndex, input[index] == "." {
            let fraction = input.index(after: index)
            guard fraction < input.endIndex, isASCIIDigit(input[fraction]) else { return nil }
            index = consumeDigits(input, from: fraction)
        }
        if let exponentEnd = consumeExponentIfPresent(input, from: index) {
            index = exponentEnd
        }
        return (String(input[start..<index]), index)
    }

    private static func consumeDigits(_ input: String, from start: String.Index) -> String.Index {
        var index = start
        while index < input.endIndex, isASCIIDigit(input[index]) {
            index = input.index(after: index)
        }
        return index
    }

    /// Consumes `e` / `E` with an optional sign and digits. Returns nil when the exponent is absent or incomplete,
    /// leaving `e` available as the constant.
    private static func consumeExponentIfPresent(_ input: String, from start: String.Index) -> String.Index? {
        guard start < input.endIndex, input[start] == "e" || input[start] == "E" else { return nil }
        var index = input.index(after: start)
        if index < input.endIndex, input[index] == "+" || input[index] == "-" {
            index = input.index(after: index)
        }
        let digits = index
        while index < input.endIndex, isASCIIDigit(input[index]) {
            index = input.index(after: index)
        }
        if index == digits { return nil }
        return index
    }

    private static func scanIdentifier(_ input: String, from start: String.Index) -> (lexeme: String, end: String.Index) {
        var index = input.index(after: start)
        while index < input.endIndex, isIdentifierContinuation(input[index]) {
            index = input.index(after: index)
        }
        return (String(input[start..<index]), index)
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        character >= "0" && character <= "9"
    }

    private static func isIdentifierStart(_ character: Character) -> Bool {
        character.isLetter || character == "_"
    }

    private static func isIdentifierContinuation(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}

public enum MathParser: Sendable {
    public static let maximumDepth = 64

    public static func parse(_ tokens: [MathToken]) -> MathExpression? {
        var parser = Parser(tokens: tokens)
        guard let expression = parser.parseExpression() else { return nil }
        guard parser.index == tokens.count else { return nil }
        return expression
    }

    private struct Parser {
        var tokens: [MathToken]
        var index = 0
        var depth = 0

        mutating func parseExpression() -> MathExpression? {
            guard var left = parseTerm() else { return nil }
            while index < tokens.count {
                if consume(.plus) {
                    guard let right = parseTerm() else { return nil }
                    left = .binary(.add, left, right)
                } else if consume(.minus) {
                    guard let right = parseTerm() else { return nil }
                    left = .binary(.subtract, left, right)
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseTerm() -> MathExpression? {
            guard var left = parseUnary() else { return nil }
            while index < tokens.count {
                if consume(.multiply) {
                    guard let right = parseUnary() else { return nil }
                    left = .binary(.multiply, left, right)
                } else if consume(.divide) {
                    guard let right = parseUnary() else { return nil }
                    left = .binary(.divide, left, right)
                } else if consume(.modulo) {
                    guard let right = parseUnary() else { return nil }
                    left = .binary(.modulo, left, right)
                } else if startsImplicitMultiply {
                    guard let right = parseUnary() else { return nil }
                    left = .binary(.multiply, left, right)
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseUnary() -> MathExpression? {
            if consume(.plus) {
                guard enter() else { return nil }
                defer { leave() }
                guard let expression = parseUnary() else { return nil }
                return .unaryPlus(expression)
            }
            if consume(.minus) {
                guard enter() else { return nil }
                defer { leave() }
                guard let expression = parseUnary() else { return nil }
                return .unaryMinus(expression)
            }
            return parsePower()
        }

        /// `^` is right-associative and binds tighter than unary minus, so `-2^2` is `-(2^2)`.
        mutating func parsePower() -> MathExpression? {
            guard let base = parsePrimary() else { return nil }
            guard consume(.power) else { return base }
            guard enter() else { return nil }
            defer { leave() }
            guard let exponent = parseUnary() else { return nil }
            return .binary(.power, base, exponent)
        }

        mutating func parsePrimary() -> MathExpression? {
            guard index < tokens.count else { return nil }
            switch tokens[index] {
            case .number(let lexeme):
                index += 1
                return .number(lexeme)
            case .identifier(let name):
                index += 1
                let lowered = name.lowercased()
                if isFunction(lowered), peek(.leftParen) {
                    index += 1
                    guard enter() else { return nil }
                    defer { leave() }
                    guard let argument = parseExpression() else { return nil }
                    guard consume(.rightParen) else { return nil }
                    return .call(lowered, argument)
                }
                if lowered == "pi" || lowered == "e" {
                    return .constant(lowered)
                }
                return nil
            case .leftParen:
                index += 1
                guard enter() else { return nil }
                defer { leave() }
                guard let expression = parseExpression() else { return nil }
                guard consume(.rightParen) else { return nil }
                return expression
            default:
                return nil
            }
        }

        var startsImplicitMultiply: Bool {
            guard index < tokens.count else { return false }
            switch tokens[index] {
            case .number, .identifier, .leftParen:
                return true
            default:
                return false
            }
        }

        func peek(_ token: MathToken) -> Bool {
            index < tokens.count && tokens[index] == token
        }

        mutating func consume(_ token: MathToken) -> Bool {
            guard peek(token) else { return false }
            index += 1
            return true
        }

        mutating func enter() -> Bool {
            depth += 1
            return depth <= MathParser.maximumDepth
        }

        mutating func leave() {
            depth -= 1
        }
    }

    private static func isFunction(_ name: String) -> Bool {
        switch name {
        case "sqrt", "abs", "round", "floor", "ceil", "sin", "cos", "tan", "log", "ln":
            true
        default:
            false
        }
    }
}

public enum MathEvaluator: Sendable {
    public static func evaluate(_ expression: MathExpression) -> MathNumber? {
        guard let value = eval(expression), value.isFinite else { return nil }
        let raw = value.rawValue
        let formatted = value.formattedValue
        guard !raw.isEmpty, !formatted.isEmpty else { return nil }
        return MathNumber(rawValue: raw, formattedValue: formatted)
    }

    private enum Value {
        case decimal(Decimal)
        case double(Double)

        var isFinite: Bool {
            switch self {
            case .decimal(let decimal):
                decimalIsFinite(decimal)
            case .double(let double):
                double.isFinite
            }
        }

        var asDouble: Double? {
            switch self {
            case .decimal(let decimal):
                let value = NSDecimalNumber(decimal: decimal).doubleValue
                return value.isFinite ? value : nil
            case .double(let double):
                return double.isFinite ? double : nil
            }
        }

        var rawValue: String {
            switch self {
            case .decimal(let decimal):
                formatDecimal(decimal, grouping: false)
            case .double(let double):
                formatDouble(double, grouping: false)
            }
        }

        var formattedValue: String {
            switch self {
            case .decimal(let decimal):
                formatDecimal(decimal, grouping: true, locale: .current)
            case .double(let double):
                formatDouble(double, grouping: true, locale: .current)
            }
        }
    }

    private static func eval(_ expression: MathExpression) -> Value? {
        switch expression {
        case .number(let lexeme):
            guard let decimal = parseDecimal(lexeme) else { return nil }
            return .decimal(decimal)
        case .constant(let name):
            switch name {
            case "pi": return .double(Double.pi)
            case "e": return .double(exp(1))
            default: return nil
            }
        case .unaryPlus(let inner):
            return eval(inner)
        case .unaryMinus(let inner):
            guard let value = eval(inner) else { return nil }
            return negate(value)
        case .binary(let op, let lhs, let rhs):
            guard let left = eval(lhs), let right = eval(rhs) else { return nil }
            return apply(op, left, right)
        case .call(let name, let argument):
            guard let value = eval(argument) else { return nil }
            return applyCall(name, value)
        }
    }

    private static func apply(_ op: MathBinaryOperator, _ lhs: Value, _ rhs: Value) -> Value? {
        switch op {
        case .add:
            return operate(lhs, rhs, decimal: { $0 + $1 }, double: { $0 + $1 })
        case .subtract:
            return operate(lhs, rhs, decimal: { $0 - $1 }, double: { $0 - $1 })
        case .multiply:
            return operate(lhs, rhs, decimal: { $0 * $1 }, double: { $0 * $1 })
        case .divide:
            return divide(lhs, rhs)
        case .modulo:
            return modulo(lhs, rhs)
        case .power:
            return power(lhs, rhs)
        }
    }

    private static func operate(
        _ lhs: Value,
        _ rhs: Value,
        decimal: (Decimal, Decimal) -> Decimal,
        double: (Double, Double) -> Double
    ) -> Value? {
        switch (lhs, rhs) {
        case let (.decimal(left), .decimal(right)):
            let result = decimal(left, right)
            return decimalIsFinite(result) ? .decimal(result) : nil
        default:
            guard let left = lhs.asDouble, let right = rhs.asDouble else { return nil }
            let result = clean(double(left, right))
            return result.isFinite ? .double(result) : nil
        }
    }

    private static func divide(_ lhs: Value, _ rhs: Value) -> Value? {
        switch (lhs, rhs) {
        case let (.decimal(left), .decimal(right)):
            if right == 0 { return nil }
            let result = left / right
            return decimalIsFinite(result) ? .decimal(result) : nil
        default:
            guard let left = lhs.asDouble, let right = rhs.asDouble, right != 0 else { return nil }
            let result = clean(left / right)
            return result.isFinite ? .double(result) : nil
        }
    }

    private static func modulo(_ lhs: Value, _ rhs: Value) -> Value? {
        if case .decimal(let left) = lhs, case .decimal(let right) = rhs,
           let result = decimalModulo(left, right) {
            return .decimal(result)
        }
        guard let left = lhs.asDouble, let right = rhs.asDouble, right != 0 else { return nil }
        let result = clean(left.truncatingRemainder(dividingBy: right))
        return result.isFinite ? .double(result) : nil
    }

    private static func decimalModulo(_ lhs: Decimal, _ rhs: Decimal) -> Decimal? {
        if rhs == 0 || !decimalIsFinite(lhs) || !decimalIsFinite(rhs) { return nil }
        guard exactInteger(lhs) != nil, exactInteger(rhs) != nil else { return nil }
        let quotient = lhs / rhs
        let truncated = truncTowardZero(quotient)
        let result = lhs - rhs * truncated
        return decimalIsFinite(result) ? result : nil
    }

    private static func power(_ base: Value, _ exponent: Value) -> Value? {
        if case .decimal(let baseDecimal) = base, case .decimal(let exponentDecimal) = exponent,
           let integer = exactInteger(exponentDecimal) {
            if let result = decimalPower(baseDecimal, integer) {
                return .decimal(result)
            }
            return nil
        }
        guard let baseDouble = base.asDouble, let exponentDouble = exponent.asDouble else { return nil }
        if baseDouble < 0, exponentDouble.rounded() != exponentDouble { return nil }
        let result = clean(pow(baseDouble, exponentDouble))
        return result.isFinite ? .double(result) : nil
    }

    private static func decimalPower(_ base: Decimal, _ exponent: Int) -> Decimal? {
        if exponent == 0 {
            return base == 0 ? nil : Decimal(1)
        }
        if base == 0 {
            return exponent > 0 ? Decimal(0) : nil
        }
        let negative = exponent < 0
        var remaining = abs(exponent)
        if remaining > 10_000 { return nil }
        var result = Decimal(1)
        var factor = base
        while remaining > 0 {
            if remaining & 1 == 1 {
                result *= factor
                if !decimalIsFinite(result) { return nil }
            }
            remaining >>= 1
            if remaining > 0 {
                factor *= factor
                if !decimalIsFinite(factor) { return nil }
            }
        }
        if negative {
            if result == 0 { return nil }
            let inverse = Decimal(1) / result
            return decimalIsFinite(inverse) ? inverse : nil
        }
        return result
    }

    private static func applyCall(_ name: String, _ value: Value) -> Value? {
        switch name {
        case "abs":
            return absolute(value)
        case "round":
            return roundValue(value)
        case "floor":
            return floorValue(value)
        case "ceil":
            return ceilValue(value)
        case "sqrt":
            guard let number = value.asDouble, number >= 0 else { return nil }
            let result = clean(number.squareRoot())
            return result.isFinite ? .double(result) : nil
        case "sin":
            return transcendental(value, sin)
        case "cos":
            return transcendental(value, cos)
        case "tan":
            return transcendental(value, tan)
        case "log":
            guard let number = value.asDouble, number > 0 else { return nil }
            let result = clean(log10(number))
            return result.isFinite ? .double(result) : nil
        case "ln":
            guard let number = value.asDouble, number > 0 else { return nil }
            let result = clean(log(number))
            return result.isFinite ? .double(result) : nil
        default:
            return nil
        }
    }

    private static func transcendental(_ value: Value, _ function: (Double) -> Double) -> Value? {
        guard let number = value.asDouble else { return nil }
        let result = clean(function(number))
        return result.isFinite ? .double(result) : nil
    }

    private static func absolute(_ value: Value) -> Value? {
        switch value {
        case .decimal(let decimal):
            if !decimalIsFinite(decimal) { return nil }
            return .decimal(decimal < 0 ? -decimal : decimal)
        case .double(let double):
            return double.isFinite ? .double(abs(double)) : nil
        }
    }

    private static func roundValue(_ value: Value) -> Value? {
        switch value {
        case .decimal(let decimal):
            guard let rounded = roundHalfAwayFromZero(decimal) else { return nil }
            return .decimal(rounded)
        case .double(let double):
            return double.isFinite ? .double(double.rounded()) : nil
        }
    }

    private static func floorValue(_ value: Value) -> Value? {
        switch value {
        case .decimal(let decimal):
            guard let floored = floorDecimal(decimal) else { return nil }
            return .decimal(floored)
        case .double(let double):
            return double.isFinite ? .double(double.rounded(.down)) : nil
        }
    }

    private static func ceilValue(_ value: Value) -> Value? {
        switch value {
        case .decimal(let decimal):
            guard let ceiled = ceilDecimal(decimal) else { return nil }
            return .decimal(ceiled)
        case .double(let double):
            return double.isFinite ? .double(double.rounded(.up)) : nil
        }
    }

    private static func negate(_ value: Value) -> Value? {
        switch value {
        case .decimal(let decimal):
            let result = -decimal
            return decimalIsFinite(result) ? .decimal(result) : nil
        case .double(let double):
            let result = -double
            return result.isFinite ? .double(result) : nil
        }
    }

    private static func parseDecimal(_ lexeme: String) -> Decimal? {
        let cleaned = lexeme.replacingOccurrences(of: ",", with: "")
        guard let decimal = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        return decimalIsFinite(decimal) ? decimal : nil
    }

    private static func exactInteger(_ decimal: Decimal) -> Int? {
        guard decimalIsFinite(decimal) else { return nil }
        if decimal > Decimal(Int.max) || decimal < Decimal(Int.min) { return nil }
        var truncated = Decimal()
        var input = decimal
        NSDecimalRound(&truncated, &input, 0, .down)
        guard truncated == decimal else { return nil }
        return NSDecimalNumber(decimal: decimal).intValue
    }

    private static func roundHalfAwayFromZero(_ decimal: Decimal) -> Decimal? {
        guard decimalIsFinite(decimal) else { return nil }
        let negative = decimal < 0
        let magnitude = negative ? -decimal : decimal
        var truncated = Decimal()
        var input = magnitude
        NSDecimalRound(&truncated, &input, 0, .down)
        let fraction = magnitude - truncated
        var rounded = truncated
        if fraction >= Decimal(1) / Decimal(2) {
            rounded += 1
        }
        let signed = negative ? -rounded : rounded
        return decimalIsFinite(signed) ? signed : nil
    }

    /// `.down` moves toward −∞ and `.up` toward +∞ on this SDK.
    private static func floorDecimal(_ decimal: Decimal) -> Decimal? {
        guard decimalIsFinite(decimal) else { return nil }
        var result = Decimal()
        var input = decimal
        NSDecimalRound(&result, &input, 0, .down)
        return decimalIsFinite(result) ? result : nil
    }

    private static func ceilDecimal(_ decimal: Decimal) -> Decimal? {
        guard decimalIsFinite(decimal) else { return nil }
        var result = Decimal()
        var input = decimal
        NSDecimalRound(&result, &input, 0, .up)
        return decimalIsFinite(result) ? result : nil
    }

    /// Integer truncation toward zero. `.down` alone goes toward −∞, which is wrong for negative quotients.
    private static func truncTowardZero(_ decimal: Decimal) -> Decimal {
        var result = Decimal()
        var input = decimal
        NSDecimalRound(&result, &input, 0, decimal >= 0 ? .down : .up)
        return result
    }

    private static func decimalIsFinite(_ decimal: Decimal) -> Bool {
        NSDecimalNumber(decimal: decimal) != .notANumber
    }

    /// Snaps values that are an ulp away from a clean integer (`sin(pi)`, `ln(e)`).
    private static func clean(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        if abs(value) < 1e-12 { return 0 }
        let nearest = value.rounded()
        let tolerance = 1e-9 * max(1, abs(nearest))
        if abs(value - nearest) <= tolerance { return nearest }
        return value
    }

    private static func makeFormatter(usesGroupingSeparator: Bool, locale: Locale = Locale(identifier: "en_US_POSIX")) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = usesGroupingSeparator ? locale : Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = usesGroupingSeparator
        formatter.minimumFractionDigits = 0
        return formatter
    }

    private static func formatDecimal(_ decimal: Decimal, grouping: Bool, locale: Locale = Locale(identifier: "en_US_POSIX")) -> String {
        if decimal == 0 { return "0" }
        let formatter = makeFormatter(usesGroupingSeparator: grouping, locale: locale)
        formatter.maximumFractionDigits = 34
        formatter.decimalSeparator = grouping ? formatter.decimalSeparator : "."
        formatter.minusSign = "-"
        let number = NSDecimalNumber(decimal: decimal)
        let rendered = formatter.string(from: number) ?? number.stringValue
        return grouping ? rendered : trimTrailingZeros(rendered)
    }

    private static func formatDouble(_ value: Double, grouping: Bool, locale: Locale = Locale(identifier: "en_US_POSIX")) -> String {
        let cleaned = clean(value)
        if cleaned == 0 { return "0" }
        let formatter = makeFormatter(usesGroupingSeparator: grouping, locale: locale)
        formatter.maximumFractionDigits = 12
        if !grouping {
            formatter.decimalSeparator = "."
            formatter.minusSign = "-"
        }
        let rendered = formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
        return grouping ? rendered : trimTrailingZeros(rendered)
    }

    private static func trimTrailingZeros(_ rendered: String) -> String {
        guard rendered.contains(".") else { return rendered }
        var value = rendered
        while value.hasSuffix("0") {
            value.removeLast()
        }
        if value.hasSuffix(".") {
            value.removeLast()
        }
        if value == "-0" { return "0" }
        return value
    }
}

public enum MathEngine: Sendable {
    private static let isoDate = #"^\d{4}-\d{1,2}-\d{1,2}$"#

    public static func evaluate(_ query: String) -> MathEvaluation? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if trimmed.range(of: isoDate, options: .regularExpression) != nil { return nil }
        guard let tokens = MathTokenizer.tokenize(trimmed) else { return nil }
        guard let expression = MathParser.parse(tokens) else { return nil }
        guard expression.containsOperatorOrCall else { return nil }
        guard let number = MathEvaluator.evaluate(expression) else { return nil }
        return MathEvaluation(
            expression: trimmed,
            formattedValue: number.formattedValue,
            rawValue: number.rawValue
        )
    }
}
