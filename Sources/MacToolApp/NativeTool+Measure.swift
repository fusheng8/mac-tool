import Foundation
import PhoneNumberKit

extension NativeTool {
    static let fontNames: [String] = (try? resource("FontNames")) ?? ["Standard"]

    private func quantity(_ key: String) throws -> Double {
        guard let v = Double(self[key]), v.isFinite else { throw ToolIssue("请检查\(key)") }
        return v
    }

    func measure() throws -> String {
        func format(_ v: Double) -> String { v.isFinite ? String(format: "%.10g", v) : "无定义" }
        switch id {
        case "math":
            var parser = Calculator(input)
            return try format(parser.result())
        case "eta":
            let done = try quantity("已完成")
            let total = try quantity("总量")
            let elapsed = try quantity("已用秒数")
            guard done > 0, total >= done, elapsed > 0 else { throw ToolIssue("进度与用时需大于零，且已完成量不能超过总量") }
            let remaining = (total - done) * elapsed / done
            guard remaining < 1e11 else { throw ToolIssue("时间超出范围") }
            return
                "进度  \(format(done/total*100))%\n平均速度  \(format(done/elapsed)) / 秒\n预计剩余  \(format(remaining)) 秒\n完成于  \(Date().addingTimeInterval(remaining).formatted())"
        case "percent":
            let a = try quantity("数值 A")
            let b = try quantity("数值 B")
            return
                "A 的 B%  \(format(a*b/100))\nA 占 B  \(format(a/b*100))%\n从 A 到 B  \(format((b-a)/a*100))%\nA 增加 B%  \(format(a*(1+b/100)))\nA 减少 B%  \(format(a*(1-b/100)))"
        case "benchmark":
            var baseline: Double?
            return try input.split(whereSeparator: \.isNewline).map { line in
                let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let values = try pair.last!.split { $0.isWhitespace || $0 == "," }.map { item -> Double in
                    guard let v = Double(item), v.isFinite else { throw ToolIssue("每行填写名称和一组数值") }
                    return v
                }.sorted()
                guard !values.isEmpty else { throw ToolIssue() }
                let avg = values.reduce(0, +) / Double(values.count)
                let median = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
                let deviation = sqrt(values.reduce(0) { $0 + pow($1 - avg, 2) } / Double(values.count))
                let relative = baseline.map { "  较首组 \(format(100*(avg/$0-1)))%" } ?? ""
                if baseline == nil { baseline = avg }
                let title = pair.count == 2 ? String(pair[0]) : "样本"
                return
                    "\(title)  \(values.count) 次\(relative)\n均值 \(format(avg)) \(self["单位"]) · 中位 \(format(median)) · 标准差 \(format(deviation))\n范围 \(format(values.first!)) – \(format(values.last!))"
            }.joined(separator: "\n\n")
        case "lorem":
            let words =
                "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua enim ad minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure in reprehenderit voluptate velit esse cillum fugiat nulla pariatur excepteur sint occaecat cupidatat non proident sunt culpa qui officia deserunt mollit anim id est"
                .split(separator: " ")
            let count = try number("每段词数", 1...2000)
            return try (0..<number("段落", 1...100)).map { p in
                let line = (0..<count).map { i -> String in
                    let word = String(p == 0 && i < 5 ? words[i] : words.randomElement()!)
                    return (i % 12 == 0 ? word.capitalized : word) + (i % 12 == 11 || i + 1 == count ? "." : "")
                }.joined(separator: " ")
                return self["格式"] == "HTML" ? "<p>\(line)</p>" : line
            }.joined(separator: "\n\n")
        case "stats":
            let words = input.split(whereSeparator: \.isWhitespace)
            return
                "字符  \(input.count)\n非空白字符  \(input.filter{ !$0.isWhitespace }.count)\nUnicode 标量  \(input.unicodeScalars.count)\n词数（空白分隔）  \(words.count)\n行数  \(input.isEmpty ? 0:input.split(omittingEmptySubsequences:false,whereSeparator:\.isNewline).count)\nUTF-8  \(input.utf8.count) 字节\nUTF-16  \(input.utf16.count * 2) 字节\n不同词  \(Set(words).count)"
        case "emoji":
            let map: [String: [String]] = try Self.resource("Emoji")
            let lines = map.keys.sorted().map { $0 + "  " + map[$0]!.joined(separator: "  ") }
            return lines.filter { trimmed.isEmpty || $0.localizedCaseInsensitiveContains(trimmed) }.joined(
                separator: "\n")
        case "mask":
            let start = try number("保留开头", 0...10000)
            let end = try number("保留结尾", 0...10000)
            guard self["替换字符"].count == 1, self["替换字符"].utf8.count <= 16 else { throw ToolIssue("请输入单个替换字符") }
            return input.components(separatedBy: "\n").map { s in
                let a = min(start, s.count)
                let b = min(end, s.count - a)
                return String(s.prefix(a)) + String(repeating: self["替换字符"], count: s.count - a - b)
                    + String(s.suffix(b))
            }.joined(separator: "\n")
        case "numeronym":
            var word = ""
            var result = ""
            func shortened() -> String {
                word.count < 4 ? word : String(word.prefix(1)) + String(word.count - 2) + String(word.suffix(1))
            }
            for c in input {
                if c.isLetter {
                    word.append(c)
                } else {
                    result += shortened()
                    result.append(c)
                    word = ""
                }
            }
            return result + shortened()
        case "ascii": return try ascii()
        case "iban": return try iban()
        case "phone":
            let resource = Bundle.main.bundleURL.pathExtension == "app"
                ? "PhoneNumberMetadata.json" : "PhoneNumberKit_PhoneNumberKit.bundle/PhoneNumberMetadata.json"
            let metadata = try Data(contentsOf: DeveloperTool.resourceRoot.appendingPathComponent(resource))
            let utility = PhoneNumberUtility(metadataCallback: { metadata })
            let phone = try utility.parse(trimmed, withRegion: self["地区"].uppercased())
            return
                "地区  \(utility.getRegionCode(of:phone) ?? "未知")   +\(phone.countryCode)\n类型  \(phone.type)\n国际  \(utility.format(phone,toType:.international))\n本地  \(utility.format(phone,toType:.national))\nE.164  \(utility.format(phone,toType:.e164))"
        default: throw ToolIssue()
        }
    }

    private func ascii() throws -> String {
        let fonts: [String: String] = try Self.resource("Fonts")
        let width = try number("宽度", 8...1024)
        guard let font = fonts[self["字体"]], input.utf8.count <= 1024 else { throw ToolIssue("请输入不超过 1024 字节的英文文本") }
        let lines = font.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let header = lines.first?.split(whereSeparator: \.isWhitespace) ?? []
        guard header.count >= 6, let blank = header[0].last, let height = Int(header[1]), height > 0,
            let comments = Int(header[5]), lines.count >= comments + 1 + 95 * height
        else { throw ToolIssue("字体格式不支持") }
        var result = [String]()
        var block = [String](repeating: "", count: height)
        var used = 0
        func flush() {
            result.append(block.joined(separator: "\n"))
            block = [String](repeating: "", count: height)
            used = 0
        }
        for c in input {
            if c.isNewline {
                flush()
                continue
            }
            guard let code = c.asciiValue, (32...126).contains(code) else { throw ToolIssue("此字体工具支持可打印 ASCII 字符") }
            let offset = comments + 1 + (Int(code) - 32) * height
            let glyph = (0..<height).map { i in
                var line = lines[offset + i]
                if let mark = line.last {
                    line.removeLast()
                    if i + 1 == height && line.last == mark { line.removeLast() }
                }
                return String(line).replacingOccurrences(of: String(blank), with: " ")
            }
            let size = glyph.map(\.count).max() ?? 0
            if used > 0 && used + size > width { flush() }
            for i in glyph.indices { block[i] += glyph[i] }
            used += size
        }
        flush()
        return result.joined(separator: "\n")
    }

    private func iban() throws -> String {
        let lengths =
            "AD24 AE23 AL28 AT20 AZ28 BA20 BE16 BG22 BH22 BI27 BR29 BY28 CH21 CR22 CY28 CZ24 DE22 DJ27 DK18 DO28 EE20 EG29 ES24 FI18 FK18 FO18 FR27 GB22 GE22 GI23 GL18 GR27 GT28 HR21 HU28 IE22 IL23 IQ23 IS26 IT27 JO30 KW30 KZ20 LB28 LC32 LI21 LT20 LU20 LV21 LY25 MC27 MD24 ME22 MK19 MN20 MR27 MT31 MU30 NI28 NL18 NO15 OM23 PK24 PL28 PS29 PT25 QA29 RO24 RS22 SA24 SC31 SD18 SE24 SI19 SK24 SM27 SO23 ST25 SV28 TL23 TN24 TR26 UA29 VA22 VG24 XK20 YE30"
        let code = trimmed.uppercased().filter { !$0.isWhitespace }
        let country = String(code.prefix(2))
        guard code.range(of: #"^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$"#, options: .regularExpression) != nil,
            lengths.split(separator: " ").contains(Substring(country + String(code.count)))
        else { throw ToolIssue("IBAN 格式、国家或长度无效") }
        let check = (code.dropFirst(4) + code.prefix(4)).utf8.reduce(0) { n, b in
            (b < 58 ? n * 10 + Int(b) - 48 : n * 100 + Int(b) - 55) % 97
        }
        let display = stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }.joined(
            separator: " ")
        return
            "\(check == 1 ? "校验通过":"校验失败")  ·  MOD 97 = \(check)\n国家  \(country)\n校验位  \(code.dropFirst(2).prefix(2))\nBBAN  \(code.dropFirst(4))\n\(display)\n\(code)"
    }
}

private struct Calculator {
    var chars: [Character]
    var index = 0
    init(_ s: String) { chars = Array(s.lowercased()) }

    mutating func take(_ c: Character) -> Bool {
        while index < chars.count && chars[index].isWhitespace { index += 1 }
        guard index < chars.count, chars[index] == c else { return false }
        index += 1
        return true
    }

    mutating func result() throws -> Double {
        let answer = try expression(0, 0)
        guard index == chars.count, answer.isFinite else { throw ToolIssue("表达式不完整或结果超出范围") }
        return answer
    }

    mutating func expression(_ minimum: Int, _ depth: Int) throws -> Double {
        guard depth < 64 else { throw ToolIssue("表达式嵌套过深") }
        var value: Double
        if take("-") {
            value = try -expression(3, depth + 1)
        } else if take("+") {
            value = try expression(3, depth + 1)
        } else if take("(") {
            value = try expression(0, depth + 1)
            guard take(")") else { throw ToolIssue("缺少右括号") }
        } else {
            let start = index
            while index < chars.count && chars[index].isLetter { index += 1 }
            let name = String(chars[start..<index])
            switch name {
            case "":
                while index < chars.count && (chars[index].isNumber || chars[index] == ".") { index += 1 }
                if index < chars.count && chars[index] == "e" {
                    index += 1
                    if index < chars.count && "+-".contains(chars[index]) { index += 1 }
                    while index < chars.count && chars[index].isNumber { index += 1 }
                }
                guard let n = Double(String(chars[start..<index])) else { throw ToolIssue("需要数值") }
                value = n
            case "π", "pi": value = .pi
            case "e": value = exp(1)
            default:
                guard take("(") else { throw ToolIssue("未知常量 \(name)") }
                let x = try expression(0, depth + 1)
                let functions: [String: (Double) -> Double] = [
                    "sin": sin, "cos": cos, "tan": tan, "asin": asin, "acos": acos, "atan": atan, "log": log10,
                    "ln": log, "exp": exp, "sqrt": sqrt, "abs": abs, "floor": floor, "ceil": ceil, "round": round,
                ]
                if take(",") {
                    let y = try expression(0, depth + 1)
                    switch name {
                    case "pow": value = pow(x, y)
                    case "min": value = min(x, y)
                    case "max": value = max(x, y)
                    default: throw ToolIssue("不支持双参数函数 \(name)")
                    }
                } else if let f = functions[name] {
                    value = f(x)
                } else {
                    throw ToolIssue("未知函数 \(name)")
                }
                guard take(")") else { throw ToolIssue("缺少右括号") }
            }
        }
        while index < chars.count {
            if chars[index].isWhitespace {
                index += 1
                continue
            }
            let op = chars[index]
            let precedence = op == "^" ? 3 : "*/%".contains(op) ? 2 : "+-".contains(op) ? 1 : -1
            if precedence < minimum { break }
            index += 1
            let rhs = try expression(precedence + (op == "^" ? 0 : 1), depth + 1)
            switch op {
            case "+": value += rhs
            case "-": value -= rhs
            case "*": value *= rhs
            case "/": value /= rhs
            case "%": value = value.truncatingRemainder(dividingBy: rhs)
            default: value = pow(value, rhs)
            }
        }
        return value
    }
}
