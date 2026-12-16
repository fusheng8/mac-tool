import Foundation

extension Data {
    var toolHex: String { map { String(format: "%02x", $0) }.joined() }
    var toolBits: String { map { String($0, radix: 2).leftPadded(8) }.joined() }
    init(toolHex value: String) throws {
        let s = Array(value.utf8)
        guard !s.isEmpty, s.count.isMultiple(of: 2) else { throw ToolIssue("需要偶数位十六进制字符") }
        self.init()
        for i in stride(from: 0, to: s.count, by: 2) {
            guard let n = UInt8(String(decoding: s[i...i + 1], as: UTF8.self), radix: 16) else {
                throw ToolIssue("无效十六进制")
            }
            append(n)
        }
    }
    init(toolBase64 text: String) throws {
        var raw = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").filter {
            !$0.isWhitespace
        }
        raw += String(repeating: "=", count: (4 - raw.count % 4) % 4)
        guard let data = Data(base64Encoded: raw) else { throw ToolIssue("无效 Base64") }
        self = data
    }
    func decodedString() throws -> String {
        guard let text = String(data: self, encoding: .utf8) else { throw ToolIssue("不是 UTF-8 文本，请使用文件解码") }
        return text
    }
}
extension String {
    func leftPadded(_ size: Int) -> String { String(repeating: "0", count: max(0, size - count)) + self }
    func replacingPattern(_ pattern: String, _ value: String) -> String {
        replacingOccurrences(of: pattern, with: value, options: .regularExpression)
    }
    var htmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

extension NativeTool {
    static let units: [(String, Double, Double)] = [
        ("摄氏度", 1, 0), ("华氏度", 1.8, 32), ("开尔文", 1, 273.15), ("兰氏度", 1.8, 491.67),
        ("列氏度", 0.8, 0), ("牛顿度", 0.33, 0), ("德利尔度", -1.5, 150), ("罗默度", 0.525, 7.5),
    ]
    func converted() throws -> ToolResult {
        let s = trimmed
        switch id {
        case "base64":
            if action != 0 { return try ToolResult(Data(toolBase64: s).decodedString()) }
            var v = Data(input.utf8).base64EncodedString()
            if self["格式"] == "URL 安全" {
                v = v.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
            }
            return ToolResult(v)
        case "base64-file":
            if action == 0 {
                guard let file, (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 64 * 1024 * 1024
                else { throw ToolIssue("请选择 64 MB 以内的文件") }
                return try ToolResult(Data(contentsOf: file).base64EncodedString())
            }
            let bytes = try Data(toolBase64: s.hasPrefix("data:") ? String(s.split(separator: ",").last ?? "") : s)
            return ToolResult("已解码 \(bytes.count) 字节", bytes: bytes, ext: "bin")
        case "date":
            let date: Date
            if action == 1 {
                date = Date()
            } else if let num = Double(s), num.isFinite, abs(num) < 1e17 {
                let seconds = abs(num) >= 1e14 ? num / 1e6 : abs(num) >= 1e11 ? num / 1000 : num
                date = Date(timeIntervalSince1970: seconds)
            } else {
                let iso = ISO8601DateFormatter()
                let local = DateFormatter()
                local.locale = Locale(identifier: "en_US_POSIX")
                local.dateFormat = s.count == 10 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss"
                var value = iso.date(from: s) ?? local.date(from: s)
                iso.formatOptions.insert(.withFractionalSeconds)
                if value == nil { value = iso.date(from: s) }
                guard let value else { throw ToolIssue("请输入 Unix 时间、ISO 8601 或 yyyy-MM-dd HH:mm:ss") }
                date = value
            }
            let t = date.timeIntervalSince1970
            let iso = ISO8601DateFormatter()
            iso.formatOptions.insert(.withFractionalSeconds)
            return ToolResult(
                "本地  \(date.formatted(date:.numeric,time:.standard))  \(TimeZone.current.identifier)\nUTC  \(iso.string(from:date))\nUnix 秒  \(Int64(t))\n毫秒  \(Int64((t*1000).rounded()))\n微秒  \(Int64((t*1e6).rounded()))\nExcel  \(t/86400+25569)"
            )
        case "temp":
            guard let u = Self.units.first(where: { $0.0 == self["输入单位"] }), let value = Double(s) else {
                throw ToolIssue()
            }
            let c = (value - u.2) / u.1
            return ToolResult(
                Self.units.map { $0.0 + "  " + String(format: "%.9g", c * $0.1 + $0.2) }.joined(separator: "\n"))
        case "base":
            let source = try number("输入进制", 2...36)
            let target = try number("目标进制", 2...36)
            var bases = [target]
            bases += [2, 8, 10, 16, 36].filter { $0 != target }
            return try ToolResult(
                bases.map { "\($0) 进制   " + (try radix(s, from: source, to: $0)) }.joined(separator: "\n"))
        case "roman":
            let table = [
                ("M", 1000), ("CM", 900), ("D", 500), ("CD", 400), ("C", 100), ("XC", 90), ("L", 50), ("XL", 40),
                ("X", 10), ("IX", 9), ("V", 5), ("IV", 4), ("I", 1),
            ]
            func roman(_ value: Int) throws -> String {
                guard (1...3999).contains(value) else { throw ToolIssue("支持 1 至 3999") }
                var n = value
                var result = ""
                for (token, cost) in table {
                    while n >= cost {
                        result += token
                        n -= cost
                    }
                }
                return result
            }
            if let n = Int(s) { return try ToolResult(roman(n)) }
            var rest = s.uppercased()[...]
            var n = 0
            for (token, cost) in table {
                while rest.hasPrefix(token) {
                    rest = rest.dropFirst(token.count)
                    n += cost
                }
            }
            guard try roman(n) == s.uppercased() else { throw ToolIssue() }
            return ToolResult(String(n))
        case "case":
            let words = input.replacingPattern("([a-z0-9])([A-Z])", "$1 $2").lowercased().split {
                !$0.isLetter && !$0.isNumber
            }.map(String.init)
            let caps = words.map(\.capitalized)
            let camel = (words.first ?? "") + caps.dropFirst().joined()
            let lines: [String] = [
                "camelCase  " + camel, "PascalCase  " + caps.joined(), "snake_case  " + words.joined(separator: "_"),
                "kebab-case  " + words.joined(separator: "-"), "常量  " + words.joined(separator: "_").uppercased(),
                "标题  " + caps.joined(separator: " "), "路径  " + words.joined(separator: "/"),
                "点分  " + words.joined(separator: "."),
                "大写  " + input.uppercased(), "小写  " + input.lowercased(),
            ]
            return ToolResult(lines.joined(separator: "\n"))
        case "binary":
            if action == 0 {
                return ToolResult(input.utf8.map { String($0, radix: 2).leftPadded(8) }.joined(separator: " "))
            }
            let bits = s.filter { !$0.isWhitespace }
            guard bits.count % 8 == 0 else { throw ToolIssue("每字节应有 8 位") }
            return try ToolResult(Self.bitData(String(bits)).decodedString())
        case "nato":
            let words =
                "Alfa Bravo Charlie Delta Echo Foxtrot Golf Hotel India Juliett Kilo Lima Mike November Oscar Papa Quebec Romeo Sierra Tango Uniform Victor Whiskey X-ray Yankee Zulu"
                .components(separatedBy: " ")
            let table = Dictionary(uniqueKeysWithValues: zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ", words))
            if action == 0 {
                return ToolResult(input.uppercased().map { table[$0] ?? String($0) }.joined(separator: " "))
            }
            return ToolResult(
                s.components(separatedBy: " ").map { w in
                    table.first { $0.value.lowercased() == w.lowercased() }.map { String($0.key) } ?? w
                }.joined())
        case "unicode":
            let fmt = self["码点格式"]
            let decimal = fmt == "十进制"
            if action == 0 {
                return ToolResult(
                    input.unicodeScalars.map {
                        decimal ? String($0.value) : fmt + String($0.value, radix: 16, uppercase: true).leftPadded(4)
                    }.joined(separator: " "))
            }
            let items = s.replacingOccurrences(of: "\\u", with: " ").replacingOccurrences(of: "U+", with: " ").split(
                whereSeparator: \.isWhitespace)
            let scalars = try items.map { raw -> String in
                guard let n = UInt32(raw, radix: decimal ? 10 : 16), let scalar = UnicodeScalar(n) else {
                    throw ToolIssue()
                }
                return String(scalar)
            }
            return ToolResult(scalars.joined())
        case "list":
            func separator(_ key: String) -> String {
                self[key].replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t")
            }
            var values = input.components(separatedBy: separator("输入分隔")).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
            if self["重复项"] == "去重" {
                var seen = Set<String>()
                values = values.filter { seen.insert($0).inserted }
            }
            switch self["排序"] {
            case "升序": values.sort()
            case "降序": values.sort(by: >)
            case "逆序": values.reverse()
            case "打乱": values.shuffle()
            default: break
            }
            let added = self["前缀"].utf8.count + self["后缀"].utf8.count + separator("输出分隔").utf8.count
            guard values.count * added <= 8_388_608 else { throw ToolIssue("展开后的列表过大") }
            let result = values.map { self["前缀"] + $0 + self["后缀"] }.joined(separator: separator("输出分隔"))
            return ToolResult(result)
        case "color": return try ToolResult(ToolColor(s).description)
        default: throw ToolIssue()
        }
    }

    static func bitData(_ bits: String) throws -> Data {
        var value: UInt8 = 0
        var count = 0
        var data = Data()
        for bit in bits.utf8 {
            guard bit == 48 || bit == 49 else { throw ToolIssue("无效二进制") }
            value = (value << 1) | (bit - 48)
            count += 1
            if count == 8 {
                data.append(value)
                count = 0
                value = 0
            }
        }
        return data
    }
    private func radix(_ s: String, from: Int, to: Int) throws -> String {
        let symbols = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        var digits = [0]
        let value = s.hasPrefix("-") ? s.dropFirst() : s[...]
        guard !value.isEmpty, value.utf8.count <= 4096 else { throw ToolIssue("请输入 1 至 4096 位整数") }
        for char in value.lowercased() {
            guard var carry = symbols.firstIndex(of: char), carry < from else { throw ToolIssue("输入含当前进制不支持的字符") }
            for i in digits.indices {
                let v = digits[i] * from + carry
                digits[i] = v % to
                carry = v / to
            }
            while carry > 0 {
                digits.append(carry % to)
                carry /= to
            }
        }
        return (s.hasPrefix("-") ? "-" : "") + String(digits.reversed().map { symbols[$0] })
    }
}
