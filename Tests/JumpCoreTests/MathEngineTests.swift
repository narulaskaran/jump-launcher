import Foundation
import JumpCore
import Testing

private func raw(_ query: String) -> String? {
    MathEngine.evaluate(query)?.rawValue
}

@Test func mathDecimalAdditionIsExact() {
    let result = MathEngine.evaluate("0.1 + 0.2")
    #expect(result?.rawValue == "0.3")
    #expect(result?.expression == "0.1 + 0.2")
    #expect(result?.formattedValue == formatted(decimal: "0.3"))
    #expect(raw("1,250 * 4") == "5000")
    #expect(MathEngine.evaluate("1250 * 4")?.formattedValue == formatted(decimal: "5000"))
    #expect(raw("(0.1 + 0.2) * 10") == "3")
}

@Test func mathHonorsPrecedenceParenthesesAndRightAssociativePower() {
    #expect(raw("2+3*4") == "14")
    #expect(raw("2*3+4") == "10")
    #expect(raw("(2+3)*4") == "20")
    #expect(raw("10-3-2") == "5")
    #expect(raw("20/2/5") == "2")
    #expect(raw("2^3^2") == "512")
    #expect(raw("2^3*2") == "16")
    #expect(raw("(2^3)^2") == "64")
    #expect(raw("-2^2") == "-4")
    #expect(raw("(-2)^2") == "4")
    #expect(raw("2^-2") == "0.25")
    #expect(raw("-5+2") == "-3")
    #expect(raw("2*-3") == "-6")
}

@Test func mathSupportsImplicitMultiplicationModuloAndFunctions() {
    #expect(raw("2(3+4)") == "14")
    #expect(raw("(2)(3)") == "6")
    #expect(raw("(2+3)4") == "20")
    let twoPi = raw("2pi")
    #expect(twoPi != nil)
    #expect(abs(Double(twoPi!)! - 2 * Double.pi) < 1e-6)
    #expect(raw("10 % 3") == "1")
    #expect(raw("10%3%2") == "1")
    #expect(raw("-10 % 3") == "-1")
    #expect(raw("sqrt(9)") == "3")
    #expect(raw("sqrt(4)") == "2")
    #expect(raw("abs(-3.50)") == "3.5")
    #expect(raw("floor(1.9)") == "1")
    #expect(raw("floor(-1.1)") == "-2")
    #expect(raw("ceil(1.1)") == "2")
    #expect(raw("ceil(-1.1)") == "-1")
    #expect(raw("round(2.5)") == "3")
    #expect(raw("round(-2.5)") == "-3")
    #expect(raw("round(2.4)") == "2")
    #expect(raw("sin(0)") == "0")
    #expect(raw("cos(0)") == "1")
    #expect(raw("tan(0)") == "0")
    #expect(raw("sin(pi)") == "0")
    #expect(raw("log(100)") == "2")
    #expect(raw("ln(e)") == "1")
    #expect(raw("4^0.5") == "2")
    #expect(raw(".5*4") == "2")
    #expect(raw("1e2 + 1") == "101")
}

@Test func mathRejectsDatesIdentifiersAndIncompleteInput() {
    let rejected = [
        "2026-12-04",
        "2026-1-1",
        "2026-12-4",
        "  2026-12-04  ",
        "1Password",
        "macOS 26-1",
        "foo-2",
        "T3 Code",
        "2 +",
        "2+",
        "",
        "   ",
        "42",
        "(42)",
        "pi",
        "hello",
        "12,50 * 2",
        "1/0",
        "1%0",
        "sqrt(-1)",
        "ln(0)",
        "log(-2)",
        "(",
        "()",
    ]
    for query in rejected {
        #expect(MathEngine.evaluate(query) == nil, "expected nil for \(query)")
    }
    #expect(raw("2026 - 12 - 4 + 0") == "2010")
}

@Test func mathParserAndTokenizerRejectUnrecognizedIdentifiers() {
    let tokens = MathTokenizer.tokenize("1,250 * 4")
    #expect(tokens == [.number("1,250"), .multiply, .number("4")])
    #expect(MathTokenizer.tokenize("12,50") == nil)
    #expect(MathParser.parse(tokens!) != nil)
    #expect(MathParser.parse([.identifier("foo"), .minus, .number("2")]) == nil)
    let parsed = MathParser.parse([.number("2"), .plus])
    #expect(parsed == nil)
}

@Test func mathDepthLimitRejectsDeepNesting() {
    let shallow = String(repeating: "(", count: 8) + "1+2" + String(repeating: ")", count: 8)
    #expect(raw(shallow) == "3")
    let deep = String(repeating: "(", count: 70) + "1+2" + String(repeating: ")", count: 70)
    #expect(MathEngine.evaluate(deep) == nil)
}

private func formatted(decimal lexeme: String) -> String {
    let decimal = Decimal(string: lexeme, locale: Locale(identifier: "en_US_POSIX"))!
    let formatter = NumberFormatter()
    formatter.locale = .current
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = true
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = 34
    return formatter.string(from: NSDecimalNumber(decimal: decimal))!
}
