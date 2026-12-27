import Foundation

/// 只解析数字和运算符，不执行输入的代码。
enum Calculation: Equatable {
    case answer(String)
    case problem(Issue)

    enum Issue: String, Error {
        case incomplete = "继续输入算式…"
        case invalid = "请检查数字、括号和运算符"
        case divisionByZero = "除数不能为零"
        case exponent = "指数须为 −1000 到 1000 之间的整数"
        case range = "数值超出计算范围"
        case complexity = "算式过长或括号层级过多"
    }

    static func evaluate(_ text: String) -> Self? {
        // 普通应用查询直接返回，纯数字仍可用来搜索应用和别名。
        guard let first = text.utf8.first,
              first >= 128 || (48...57).contains(first) || " \t\n.(=+-".utf8.contains(first) else { return nil }
        guard text.utf8.count <= 4096 else { return nil }
        let source = text.folding(options: .widthInsensitive, locale: nil)
        var input: [Character] = []
        var hasDigit = false, hasOperation = false, separated = false
        for raw in source {
            if raw.isWhitespace { separated = true; continue }
            let token: Character
            switch raw {
            case "×", "·", "x", "X": token = "*"
            case "÷": token = "/"
            case "−", "–": token = "-"
            case "0"..."9", ".", "+", "-", "*", "/", "^", "%", "(", ")", "=": token = raw
            default: return nil
            }
            if token.isNumber || token == "." {
                if separated, let last = input.last, last.isNumber || last == "." { return nil }
                if token.isNumber { hasDigit = true }
            } else if token != "(" && token != ")" {
                hasOperation = true
            }
            input.append(token)
            separated = false
        }
        guard hasDigit, hasOperation else { return nil }
        guard input.count <= 512 else { return .problem(.complexity) }
        var parser = Parser(tokens: input[...])
        do {
            _ = parser.take("=")
            let value = try parser.expression()
            _ = parser.take("=")
            guard parser.tokens.isEmpty else { return .problem(.invalid) }
            return .answer(format(value.number))
        } catch let issue as Issue {
            return .problem(issue)
        } catch {
            return .problem(.invalid)
        }
    }

    // 仅在输出时舍入，避免把循环小数带入下一步计算。极小值保留前导零后的有效位。
    private static func format(_ value: Decimal) -> String {
        guard value != 0 else { return "0" }
        let text = value.description
        guard let dot = text.firstIndex(of: ".") else { return text }
        let fraction = text[text.index(after: dot)...]
        let places = 16 + fraction.prefix(while: { $0 == "0" }).count
        guard fraction.count > places else { return text }
        var original = value, rounded = Decimal()
        NSDecimalRound(&rounded, &original, places, .plain)
        return rounded.description
    }

    private struct Value {
        var number: Decimal
        var percent = false
    }

    private struct Parser {
        var tokens: ArraySlice<Character>

        mutating func take(_ token: Character) -> Bool {
            guard tokens.first == token else { return false }
            tokens.removeFirst()
            return true
        }

        mutating func expression(minimum: Int = 0, depth: Int = 0) throws -> Value {
            guard depth < 40 else { throw Issue.complexity }
            var left: Value
            if take("(") {
                left = try expression(depth: depth + 1)
                guard take(")") else { throw tokens.isEmpty ? Issue.incomplete : Issue.invalid }
            } else if tokens.first == "-" || tokens.first == "+" {
                let negate = tokens.removeFirst() == "-"
                left = try expression(minimum: 3, depth: depth + 1)
                if negate { left.number = -left.number }
            } else {
                left = Value(number: try number())
            }

            while let op = tokens.first {
                // 后缀百分号和取余共用一个键。第二个数紧随其后时，按取余处理。
                if op == "%" {
                    let next = tokens.dropFirst().first
                    if next?.isNumber != true && next != "." && next != "(" {
                        guard !left.percent else { throw Issue.invalid }
                        tokens.removeFirst()
                        left = Value(number: try calculate(left.number, "/", 100), percent: true)
                        continue
                    }
                }
                let precedence: Int
                switch op {
                case "+", "-": precedence = 1
                case "*", "/", "%": precedence = 2
                case "^": precedence = 4
                default: return left
                }
                guard precedence >= minimum else { return left }
                tokens.removeFirst()
                // 幂运算从右往左结合，并且优先于一元负号。
                let right = try expression(minimum: op == "^" ? precedence : precedence + 1, depth: depth + 1)
                let relative = (op == "+" || op == "-") && right.percent && !left.percent
                let operand = relative ? try calculate(left.number, "*", right.number) : right.number
                let bothPercent = (op == "+" || op == "-") && left.percent && right.percent
                left = Value(number: try calculate(left.number, op, operand), percent: bothPercent)
            }
            return left
        }

        private mutating func number() throws -> Decimal {
            guard !tokens.isEmpty else { throw Issue.incomplete }
            let original = tokens
            var hasPoint = false, digits = 0
            while let token = tokens.first {
                if token.isNumber {
                    digits += 1
                } else if token == "." && !hasPoint {
                    hasPoint = true
                } else { break }
                tokens.removeFirst()
            }
            guard digits > 0 else { throw tokens.isEmpty ? Issue.incomplete : Issue.invalid }
            let literal = String(original[..<tokens.startIndex])
            guard digits <= 38, let value = Decimal(string: literal, locale: Locale(identifier: "en_US_POSIX")),
                  value.isFinite else { throw Issue.range }
            return value
        }

        private func calculate(_ lhs: Decimal, _ op: Character, _ rhs: Decimal) throws -> Decimal {
            var a = lhs, b = rhs, result = Decimal()
            let status: Decimal.CalculationError
            switch op {
            case "+": status = NSDecimalAdd(&result, &a, &b, .plain)
            case "-": status = NSDecimalSubtract(&result, &a, &b, .plain)
            case "*": status = NSDecimalMultiply(&result, &a, &b, .plain)
            case "/":
                guard b != 0 else { throw Issue.divisionByZero }
                status = NSDecimalDivide(&result, &a, &b, .plain)
            case "%":
                var quotient = try calculate(a, "/", b), whole = Decimal()
                NSDecimalRound(&whole, &quotient, 0, quotient < 0 ? .up : .down)
                return try calculate(a, "-", calculate(whole, "*", b))
            case "^":
                guard b >= -1000, b <= 1000 else { throw Issue.exponent }
                let power = NSDecimalNumber(decimal: b).intValue
                guard Decimal(power) == b else { throw Issue.exponent }
                if power == 0 { return 1 }
                if power < 0 { a = try calculate(1, "/", a) }
                status = NSDecimalPower(&result, &a, abs(power), .plain)
            default: throw Issue.invalid
            }
            guard (status == .noError || status == .lossOfPrecision), result.isFinite else { throw Issue.range }
            return result
        }
    }
}
