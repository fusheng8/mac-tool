import AppKit

enum NativeHTML {
    private static let entities: [String: String] = (try? NativeTool.resource("Entities")) ?? [:]

    static func unescape(_ s: String) throws -> String {
        let pattern = try NSRegularExpression(pattern: #"&(#(?:[xX][a-fA-F0-9]+|\d+)|[A-Za-z0-9]+);"#)
        let source = s as NSString
        var text = ""
        var start = 0
        for match in pattern.matches(in: s, range: NSRange(location: 0, length: source.length)) {
            text += source.substring(with: NSRange(location: start, length: match.range.location - start))
            let name = source.substring(with: match.range(at: 1))
            let hex = name.lowercased().hasPrefix("#x")
            if let replacement = entities[name] {
                text += replacement
            } else if name.hasPrefix("#"), let n = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                let scalar = UnicodeScalar(n)
            {
                text.unicodeScalars.append(scalar)
            } else {
                text += source.substring(with: match.range)
            }
            start = NSMaxRange(match.range)
        }
        return text + source.substring(from: start)
    }

    @MainActor static func decode(_ s: String) throws -> NSAttributedString {
        guard s.utf8.count < 512_000 else { throw ToolIssue("请输入 500 KB 以内的 HTML") }
        let clean = s.replacingPattern(#"(?is)<(head|script|style)\b[^>]*>.*?</\1\s*>"#, "")
        let source = clean as NSString
        let result = NSMutableAttributedString()
        let tags = try NSRegularExpression(pattern: #"(?i)<(/?)([a-z0-9]+)\b[^>]*>"#)
        var styles = Set<String>()
        var index = 0
        func append(_ fragment: String) throws {
            var traits: NSFontTraitMask = []
            if !styles.isDisjoint(with: ["b", "strong", "h1", "h2", "h3"]) { traits.insert(.boldFontMask) }
            if !styles.isDisjoint(with: ["i", "em"]) { traits.insert(.italicFontMask) }
            let font = NSFontManager.shared.convert(
                .systemFont(ofSize: styles.contains("h1") ? 24 : 14), toHaveTrait: traits)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.labelColor, .underlineStyle: styles.contains("u") ? 1 : 0,
            ]
            result.append(try NSAttributedString(string: unescape(fragment), attributes: attrs))
        }
        for match in tags.matches(in: clean, range: NSRange(location: 0, length: source.length)) {
            try append(source.substring(with: NSRange(location: index, length: match.range.location - index)))
            let tag = source.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length > 0
            if closing { styles.remove(tag) } else { styles.insert(tag) }
            if tag == "br" || (closing && ["p", "div", "li", "h1", "h2", "h3"].contains(tag)) { try append("\n") }
            index = NSMaxRange(match.range)
        }
        try append(source.substring(from: index))
        return result
    }
}

extension NativeTool {
    static let permissions = ["rwx", "rw-", "r-x", "r--", "-wx", "-w-", "--x", "---"]

    func textUtility() throws -> String {
        switch id {
        case "url-codec":
            if action == 1 {
                guard let result = input.removingPercentEncoding else { throw ToolIssue("无效 URL 编码") }
                return result
            }
            let symbols = self["范围"] == "参数" ? "-_.!~*'()" : "-_.!~*'();,/?:@&=+$#"
            let allowed = CharacterSet(
                charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" + symbols)
            guard let result = input.addingPercentEncoding(withAllowedCharacters: allowed) else { throw ToolIssue() }
            return result
        case "html": return try action == 0 ? input.htmlEscaped : NativeHTML.unescape(input)
        case "url", "safelink":
            guard let url = URLComponents(string: trimmed), let scheme = url.scheme else {
                throw ToolIssue("请输入含协议的完整 URL")
            }
            let pairs = url.queryItems ?? []
            if id == "safelink" {
                guard let target = pairs.first(where: { $0.name.lowercased() == "url" })?.value,
                    let u = URLComponents(string: target),
                    ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil
                else { throw ToolIssue("未找到目标 URL") }
                return target
            }
            let items = pairs.map { $0.name + "  =  " + ($0.value ?? "") }
            let rows = [
                "协议  " + scheme, "主机  " + (url.host ?? ""), "端口  " + (url.port.map(String.init) ?? "默认"),
                "用户  " + (url.user ?? ""), "路径  " + url.path, "片段  " + (url.fragment ?? ""), "查询参数",
            ]
            return (rows + items).joined(separator: "\n")
        case "basic-auth":
            if action == 0 {
                guard !self["用户名"].contains(":") else { throw ToolIssue("用户名不能含冒号") }
                return "Authorization: Basic " + Data((self["用户名"] + ":" + self["密码"]).utf8).base64EncodedString()
            }
            let encoded = trimmed.replacingPattern(#"(?i)^(authorization:\s*)?basic\s+"#, "")
            let pair = try Data(toolBase64: encoded).decodedString().split(
                separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { throw ToolIssue("无效 Basic 请求头") }
            return "用户名  \(pair[0])\n密码  \(pair[1])"
        case "meta":
            let title = self["标题"]
            let image = self["图片"]
            var rows = ["<title>\(title.htmlEscaped)</title>"]
            let values = [
                ("description", input), ("og:title", title), ("og:description", input), ("og:type", self["类型"]),
                ("og:url", self["URL"]), ("og:site_name", self["站点"]), ("og:image", image),
                ("twitter:card", self["卡片"]), ("twitter:title", title), ("twitter:description", input),
                ("twitter:image", image),
            ]
            for (key, v) in values where !v.isEmpty {
                let attr = key.hasPrefix("og:") ? "property" : "name"
                rows.append("<meta \(attr)=\"\(key)\" content=\"\(v.htmlEscaped)\">")
            }
            return rows.joined(separator: "\n")
        case "mime":
            let database: [String: [String]] = try Self.resource("Mime")
            let query = trimmed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return database.keys.sorted().filter { $0.contains(query) || database[$0]!.contains(query) }
                .map { $0 + "   " + database[$0]!.joined(separator: ", ") }.joined(separator: "\n")
        case "jwt":
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw ToolIssue("JWT 需要三个分段") }
            let items = try parts.prefix(2).map { try Self.parseJSON(Data(toolBase64: String($0)).decodedString()) }
            var rows = try [
                "Header", Self.json(items[0], pretty: true), "Payload", Self.json(items[1], pretty: true),
                "Signature（未验证）", String(parts[2]),
            ]
            if let body = items[1] as? [String: Any] {
                for key in ["iat", "exp", "nbf"] {
                    if let seconds = body[key] as? Double, abs(seconds) < 1e11 {
                        rows.append(key + "  " + Date(timeIntervalSince1970: seconds).formatted())
                    }
                }
            }
            return rows.joined(separator: "\n")
        case "slug":
            let words = input.folding(
                options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
            )
            .lowercased().split { !$0.isLetter && !$0.isNumber }
            guard self["连接符"].utf8.count <= 16 else { throw ToolIssue("连接符过长") }
            return words.joined(separator: self["连接符"])
        case "http", "git", "regex-reference":
            let ref: [String: String] = try Self.resource("Reference")
            return (ref[id] ?? "").split(separator: "\n").filter {
                trimmed.isEmpty || $0.localizedCaseInsensitiveContains(trimmed)
            }.joined(separator: "\n")
        case "port":
            let a = try number("最小值", 1...65535)
            let b = try number("最大值", 1...65535)
            guard a <= b else { throw ToolIssue("请检查端口范围") }
            return try repeated { String(Int.random(in: a...b)) }
        case "chmod":
            var chars = trimmed
            if action == 1 {
                chars = try ["所有者", "所属组", "其他用户"].map { key in
                    guard let i = Self.permissions.firstIndex(of: self[key]) else { throw ToolIssue() }
                    return String(7 - i)
                }.joined()
            }
            guard chars.range(of: "^[0-7]{3,4}$", options: .regularExpression) != nil else {
                throw ToolIssue("请输入三位或四位八进制权限")
            }
            var permissions = Array(chars.suffix(3).map { Self.permissions[7 - $0.wholeNumberValue!] }.joined())
            if chars.count == 4, let flags = chars.first?.wholeNumberValue {
                for (i, n) in [4, 2, 1].enumerated() where flags & n != 0 {
                    let pos = i * 3 + 2
                    let lower = i == 2 ? "t" : "s"
                    permissions[pos] = Character(permissions[pos] == "x" ? lower : lower.uppercased())
                }
            }
            return "\(String(permissions))\nchmod \(chars) filename"
        case "email":
            let parts = trimmed.lowercased().split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty, !trimmed.contains(where: \.isWhitespace) else {
                throw ToolIssue("请输入电子邮箱地址")
            }
            let host = parts[1] == "googlemail.com" ? "gmail.com" : String(parts[1])
            var local = String(parts[0])
            if self["加号标签"] == "移除" { local = String(local.prefix { $0 != "+" }) }
            if host == "gmail.com" { local = local.replacingOccurrences(of: ".", with: "") }
            guard !local.isEmpty else { throw ToolIssue() }
            return local + "@" + host
        case "ua": return try userAgent()
        case "regex": return try regularExpression()
        case "diff", "json-diff": return try differences()
        default: throw ToolIssue("请使用工具面板操作")
        }
    }

    private func userAgent() throws -> String {
        func first(_ patterns: [String]) throws -> String {
            for p in patterns {
                let regex = try NSRegularExpression(pattern: p, options: .caseInsensitive)
                if let match = regex.firstMatch(in: input, range: NSRange(location: 0, length: input.utf16.count)) {
                    return (input as NSString).substring(with: match.range).replacingOccurrences(of: "_", with: ".")
                }
            }
            return "未识别"
        }
        let browser = try first([
            #"(EdgA?|OPR|Firefox|FxiOS|CriOS)/[\d.]+"#, #"Chrome/[\d.]+"#, #"Version/[\d.]+.*Safari/[\d.]+"#,
            #"curl/[\d.]+"#,
        ])
        let system = try first([#"(Windows NT|Android|Mac OS X|iPhone OS|CPU OS) [\d._]+"#, "Linux"])
        let engine = try first([#"(AppleWebKit|Gecko|Trident)/[\d.]+"#])
        let device = try first(["iPad", "iPhone", "Macintosh", "Mobile", "Windows", "Linux"])
        return "浏览器  \(browser)\n系统  \(system)\n设备  \(device)\n引擎标记  \(engine)"
    }

    private func differences() throws -> String {
        func pieces(_ s: String) throws -> [String] {
            let v = try id == "json-diff" ? Self.json(Self.parseJSON(s), pretty: true) : s
            guard v.utf8.count < 512_000 else { throw ToolIssue("单份比较文本应小于 500 KB") }
            switch self["粒度"] {
            case "字符": return v.map(String.init)
            case "词": return v.split(whereSeparator: \.isWhitespace).map(String.init)
            default: return v.components(separatedBy: "\n")
            }
        }
        let a = try pieces(input)
        let b = try pieces(other)
        guard a != b else { return "内容一致" }
        guard a.count + b.count <= 5000 else { throw ToolIssue("比较单位过多，请按行比较或缩小范围") }
        return b.difference(from: a).map { change -> String in
            switch change {
            case .insert(let i, let s, _): return "+ \(i+1)  \(s)"
            case .remove(let i, let s, _): return "− \(i+1)  \(s)"
            }
        }.joined(separator: "\n")
    }

    private func regularExpression() throws -> String {
        var pattern = self["正则表达式"]
        let flags = self["标志"]
        guard !pattern.isEmpty, pattern.utf8.count <= 1024, input.utf8.count <= 128_000,
            flags.allSatisfy({ "gimsux".contains($0) })
        else { throw ToolIssue("请输入正则表达式，支持 gimsux 标志和 128 KB 以内的文本") }
        var options = NSRegularExpression.Options()
        if flags.contains("i") { options.insert(.caseInsensitive) }
        if flags.contains("m") { options.insert(.anchorsMatchLines) }
        if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
        if flags.contains("x") { options.insert(.allowCommentsAndWhitespace) }
        let expression = try NSRegularExpression(pattern: pattern, options: options)
        if action == 1 {
            let atom = try NSRegularExpression(
                pattern: #"(\\.|(?:\[[^\]]+\])|[^()^$|])(?:\{(\d+)(?:,\d*)?\}|([*+?]))?"#)
            pattern = pattern.replacingOccurrences(of: "(?:", with: "(")
            let source = pattern as NSString
            var samples = [String]()
            for _ in 0..<30 {
                var sample = ""
                for match in atom.matches(in: pattern, range: NSRange(location: 0, length: source.length)) {
                    let literal = source.substring(with: match.range(at: 1))
                    let amount =
                        match.range(at: 2).location != NSNotFound
                        ? Int(source.substring(with: match.range(at: 2))) ?? 1
                        : (match.range(at: 3).length > 0 ? Int.random(in: 1...6) : 1)
                    guard amount <= 100, sample.utf8.count < 2048 else { throw ToolIssue("样例过长") }
                    if literal.hasPrefix("[") || literal.hasPrefix("\\") || literal == "." {
                        let token = try NSRegularExpression(pattern: "^(?:\(literal))$", options: options)
                        let choices = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@-./_ :#".filter {
                            token.firstMatch(in: String($0), range: NSRange(location: 0, length: 1)) != nil
                        }
                        for _ in 0..<amount { if let c = choices.randomElement() { sample.append(c) } }
                    } else {
                        sample += String(repeating: literal, count: amount)
                    }
                }
                if let m = expression.firstMatch(in: sample, range: NSRange(location: 0, length: sample.utf16.count)) {
                    let matched = (sample as NSString).substring(with: m.range)
                    if !matched.isEmpty && !samples.contains(matched) { samples.append(matched) }
                }
                if samples.count == 5 { break }
            }
            guard !samples.isEmpty else { throw ToolIssue("无法为该表达式生成有效样例，支持常见字符组、转义与数量限定") }
            return samples.joined(separator: "\n")
        }
        let s = input as NSString
        var lines = [String]()
        expression.enumerateMatches(in: input, options: .reportProgress, range: NSRange(location: 0, length: s.length))
        { match, _, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            guard let match else { return }
            for i in 0..<match.numberOfRanges where match.range(at: i).location != NSNotFound {
                let range = match.range(at: i)
                let label = i == 0 ? "位置 \(range.location)" : "  分组 \(i)"
                lines.append(label + "  " + s.substring(with: range))
            }
            if !flags.contains("g") || lines.count >= 2000 { stop.pointee = true }
        }
        if lines.count >= 2000 { lines.append("已截取前 2000 项") }
        return lines.isEmpty ? "没有匹配" : lines.joined(separator: "\n")
    }
}
