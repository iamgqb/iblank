import XCTest
@testable import iblank

final class CalculatorTests: XCTestCase {
    private func check(_ samples: [String: String], file: StaticString = #filePath, line: UInt = #line) {
        for (expression, result) in samples {
            XCTAssertEqual(Calculation.evaluate(expression), .answer(result), expression, file: file, line: line)
        }
    }

    func testPrecedenceSignsAndParentheses() {
        check(["1+2*3": "7", "(1+2)*3": "9", "1 + (2 - 3) * -4": "5",
               "12-3/4": "11.25", "24/4/2": "3", "3--2": "5", "-2^2": "-4",
               "(-2)^2": "4", "2^3^2": "512", "2^-3": "0.125", "2^0": "1",
               "= 4*(5+7)": "48", "18/3=": "6"])
    }

    func testDecimalOutputAndFullWidthInput() {
        check(["0.1+0.2": "0.3", "0.1+0.2-0.3": "0", ".5 + .125": "0.625",
               "1/3": "0.3333333333333333", "1/3*3": "1", "-0*5": "0",
               "9007199254740992+1": "9007199254740993", "0.00000000000000001/2": "0.000000000000000005",
               "（１２＋３）×４÷２＝": "30", "１０．５－２．５": "8", "20−2x5": "10"])
    }

    func testPercentagesAndRemainders() {
        check(["15%": "0.15", "80*25%": "20", "200-10%": "180", "200+15%": "230",
               "100+10%+10%": "121", "30%+20%": "0.5", "100*(1-15%)": "85",
               "12%5": "2", "10 % 3": "1", "-7%3": "-1"])
    }

    func testInvalidOrIncompleteExpressionsHaveNoCopyableResult() {
        for expression in ["12+", "5*(", "2^", "(1+2", "1+."] {
            XCTAssertEqual(Calculation.evaluate(expression), .problem(.incomplete), expression)
        }
        for expression in ["1..2+2", "1+2)", "1//3", "1+*3", "1+()", "1=2", "4%%"] {
            XCTAssertEqual(Calculation.evaluate(expression), .problem(.invalid), expression)
        }
        for expression in ["1/0", "12/(3-3)", "5%0", "0^-1"] {
            XCTAssertEqual(Calculation.evaluate(expression), .problem(.divisionByZero), expression)
        }
        XCTAssertEqual(Calculation.evaluate("2^0.5"), .problem(.exponent))
        XCTAssertEqual(Calculation.evaluate("2^1000"), .problem(.range))
        XCTAssertEqual(Calculation.evaluate(String(repeating: "(", count: 100) + "1+2"), .problem(.complexity))
        XCTAssertEqual(Calculation.evaluate(String(repeating: "1+", count: 300) + "2"), .problem(.complexity))
    }

    func testNumericQueriesAndExplicitAliasesKeepTheirMeaning() {
        for query in ["", "42", "12.34", "1Password", "cli", "sot", "终端", "1 2+3", "1+2abc", "1;2+3"] {
            XCTAssertNil(Calculation.evaluate(query), query)
        }
        let named = ApplicationEntry(url: URL(fileURLWithPath: "/sum"), id: "sum", title: "1+2")
        let custom = ApplicationEntry(url: URL(fileURLWithPath: "/app"), id: "app", title: "编辑器")
        let rows = LaunchResult.search([named, custom], query: "1+2", aliases: [custom.id: "1+2"],
                                       calculation: Calculation.evaluate("1+2"))
        XCTAssertEqual(rows.count, 3)
        guard rows.count == 3, case .app(let first) = rows[0], case .calculation(let result) = rows[1],
              case .app(let last) = rows[2] else { return XCTFail("别名、计算结果和普通名称的顺序错误") }
        XCTAssertEqual(first, custom)
        XCTAssertEqual(result, "3")
        XCTAssertEqual(last, named)
        let filtered = AliasItem.items(entries: [named, custom], aliases: [:], query: "1+2")
        XCTAssertEqual(filtered.map(\.id), [named.id])
    }
}
