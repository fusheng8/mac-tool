import Foundation
import TOMLKit
import Yams
import cmark_gfm

extension NativeTool {
    static func json(_ object: Any, sorted: Bool = true, pretty: Bool = false) throws -> String {
        var options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes]
        if sorted { options.insert(.sortedKeys) }
        if pretty { options.insert(.prettyPrinted) }
        return try JSONSerialization.data(withJSONObject: object, options: options).decodedString()
    }

    static func parseJSON(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }

    // Reflow validated tokens so key order, numeric precision and string escapes survive formatting.
    private func formatted(_ text: String, indent: Int) throws -> String {
        var result = ""
        var quoted = false
        var escaped = false
        var depth = 0
        var previous: Character?
        func newline() -> String { indent == 0 ? "" : "\n" + String(repeating: " ", count: depth * indent) }
        for c in text {
            guard result.utf8.count < 16_777_216 else { throw ToolIssue("展开后超过 16 MB") }
            if quoted {
                result.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
                previous = c
                continue
            }
            if c.isWhitespace { continue }
            let close = c == "}" || c == "]"
            let afterOpen = previous == "{" || previous == "["
            if close { depth = max(0, depth - 1) }
            if (close != afterOpen) || previous == "," { result += newline() }
            if c == "{" || c == "[" { depth += 1 }
            if c == "\"" { quoted = true }
            result.append(c)
            if indent > 0 && c == ":" { result += " " }
            previous = c
        }
        return result
    }

    func document() throws -> ToolResult {
        let indent = Int(self["缩进"]) ?? 2
        let sort = self["键顺序"] == "排序"
        switch id {
        case "markdown":
            guard let p = cmark_markdown_to_html(input, input.utf8.count, 0) else { throw ToolIssue("Markdown 转换失败") }
            defer { free(p) }
            return ToolResult(String(cString: p), ext: "html")
        case "docker": return try ToolResult(compose(), ext: "yaml")
        case "cron": return try ToolResult(cron())
        case "sql": return try ToolResult(sql(indent: indent), ext: "sql")
        default: break
        }
        let object: Any
        if id.hasPrefix("xml") {
            guard !input.localizedCaseInsensitiveContains("<!DOCTYPE"),
                !input.localizedCaseInsensitiveContains("<!ENTITY")
            else { throw ToolIssue("不支持 DTD 与外部实体") }
            let doc = try XMLDocument(xmlString: input, options: [.nodeLoadExternalEntitiesNever])
            guard let root = doc.rootElement(), let key = root.name else { throw ToolIssue("缺少根元素") }
            if id == "xml" { return ToolResult(doc.xmlString(options: [.nodePrettyPrint]), ext: "xml") }
            object = [key: try xmlValue(root, depth: 0)]
        } else if id.hasPrefix("yaml") {
            guard input.utf8.count <= 2_000_000 else { throw ToolIssue("请使用不超过 2 MB 的 YAML") }
            guard input.range(of: #"(?m)(^|[\s,\[{:])[*&][^\s,\[\]{}]+"#, options: .regularExpression) == nil else {
                throw ToolIssue("为限制展开体积，此工具不展开 YAML 锚点或别名")
            }
            object = try Yams.load(yaml: input) ?? NSNull()
        } else if id.hasPrefix("toml") {
            object = try Self.parseJSON(TOMLTable(string: input).convert(to: .json))
        } else {
            object = try Self.parseJSON(input)
        }
        if id.hasSuffix("yaml") {
            return try ToolResult(
                Yams.dump(object: object, indent: indent, allowUnicode: true, sortKeys: sort), ext: "yaml")
        }
        if id.hasSuffix("toml") {
            guard let map = object as? [String: Any] else { throw ToolIssue("TOML 需要顶层对象") }
            let lines = try map.keys.sorted().map { key in try Self.json(key) + " = " + tomlValue(map[key]!) }
            let table = try TOMLTable(string: lines.joined(separator: "\n"))
            return ToolResult(table.convert(), ext: "toml")
        }
        if id == "json-xml" {
            let root: XMLElement
            if let d = object as? [String: Any], d.count == 1, let (key, value) = d.first, !(value is [Any]) {
                root = try element(key, value)
            } else {
                root = try element("root", object)
            }
            return ToolResult(root.xmlString(options: .nodePrettyPrint), ext: "xml")
        }
        if id == "json-csv" {
            guard let rows = object as? [[String: Any]], !rows.isEmpty else { throw ToolIssue("请输入对象数组") }
            let sep = self["分隔符"] == "Tab" ? "\t" : self["分隔符"]
            let keys = Set(rows.flatMap(\.keys)).sorted()
            guard keys.count * rows.count < 1_000_000 else { throw ToolIssue("表格过大") }
            func field(_ v: Any?) throws -> String {
                guard let v, !(v is NSNull) else { return "" }
                let s = try (v as? String) ?? Self.json(v)
                guard s.contains(sep) || s.contains("\"") || s.contains(where: \.isNewline) else { return s }
                return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            let body = try rows.map { row in try keys.map { try field(row[$0]) }.joined(separator: sep) }
            return try ToolResult(
                ([keys.map { try field($0) }.joined(separator: sep)] + body).joined(separator: "\r\n"), ext: "csv")
        }
        let raw = try !sort && id.hasPrefix("json") ? input : Self.json(object, sorted: sort)
        return try ToolResult(formatted(raw, indent: id == "json-min" ? 0 : indent), ext: "json")
    }

    private func tomlValue(_ v: Any) throws -> String {
        if v is NSNull { throw ToolIssue("TOML 无法表达 null") }
        if let list = v as? [Any] { return try "[" + list.map(tomlValue).joined(separator: ", ") + "]" }
        if let d = v as? [String: Any] {
            return try "{ "
                + d.keys.sorted().map { try Self.json($0) + " = " + tomlValue(d[$0]!) }.joined(separator: ", ") + " }"
        }
        return try Self.json(v)
    }

    private func xmlValue(_ element: XMLElement, depth: Int) throws -> Any {
        guard depth < 128 else { throw ToolIssue("XML 嵌套过深") }
        var map = [String: Any]()
        var text = ""
        for attr in element.attributes ?? [] { map["@" + (attr.name ?? "")] = attr.stringValue ?? "" }
        for node in element.children ?? [] {
            if let child = node as? XMLElement, let key = child.name {
                let value = try xmlValue(child, depth: depth + 1)
                if let old = map[key] { map[key] = (old as? [Any] ?? [old]) + [value] } else { map[key] = value }
            } else if node.kind == .text {
                text += node.stringValue ?? ""
            }
        }
        if map.isEmpty { return text }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { map["#text"] = text }
        return map
    }

    private func element(_ key: String, _ value: Any) throws -> XMLElement {
        func valid(_ s: String) throws -> String {
            guard s.range(of: #"^[\p{L}_][\p{L}\p{N}_.-]*$"#, options: .regularExpression) != nil else {
                throw ToolIssue("非法 XML 名称 \(s)")
            }
            return s
        }
        let node = try XMLElement(name: valid(key))
        if let d = value as? [String: Any] {
            for name in d.keys.sorted() {
                let v = d[name]!
                if name.hasPrefix("@") {
                    let attr = XMLNode(kind: .attribute)
                    attr.name = try valid(String(name.dropFirst()))
                    attr.stringValue = String(describing: v)
                    node.addAttribute(attr)
                } else if name == "#text" {
                    node.stringValue = String(describing: v)
                } else {
                    for item in v as? [Any] ?? [v] { node.addChild(try element(name, item)) }
                }
            }
        } else if let list = value as? [Any] {
            for item in list { node.addChild(try element("item", item)) }
        } else if !(value is NSNull) {
            node.stringValue = try (value as? String) ?? Self.json(value)
        }
        return node
    }

    private func sql(indent: Int) throws -> String {
        let regex = try NSRegularExpression(
            pattern:
                #"(?s)--[^\n]*|/\*.*?\*/|'(?:''|\\.|[^'])*'|"(?:""|\\.|[^"])*"|`[^`]*`|\s+|[\p{L}_][\p{L}\p{N}_]*|."#)
        let lines = Set(
            "SELECT FROM WHERE HAVING JOIN GROUP ORDER LIMIT OFFSET UNION UPDATE SET INSERT VALUES DELETE WITH AND OR RETURNING"
                .split(separator: " ").map(String.init))
        let words = lines.union(
            "BY NULL BETWEEN IN LIKE IS NOT AS ASC DESC LEFT OUTER RIGHT INNER FULL DISTINCT CASE WHEN THEN ELSE END ON INTO TRUE FALSE"
                .split(separator: " ").map(String.init))
        var result = ""
        var depth = 0
        var space = false
        var last = ""
        for match in regex.matches(in: input, range: NSRange(location: 0, length: input.utf16.count)) {
            let token = (input as NSString).substring(with: match.range)
            if token.first?.isWhitespace == true {
                space = true
                continue
            }
            let key = token.uppercased()
            if key == ")" { depth = max(0, depth - 1) }
            if depth == 0 && lines.contains(key)
                && !(key == "JOIN" && ["LEFT", "INNER", "RIGHT", "FULL", "OUTER"].contains(last))
                && !result.isEmpty && !result.hasSuffix("\n")
            {
                result += "\n" + (["AND", "OR"].contains(key) ? String(repeating: " ", count: indent) : "")
            } else if space && !result.hasSuffix("\n") && ![",", ")", ";"].contains(token) {
                result += " "
            }
            if words.contains(key) && self["关键词"] != "原样" {
                result += self["关键词"] == "大写" ? key : key.lowercased()
            } else {
                result += token
            }
            if key == "(" { depth += 1 }
            if token.hasPrefix("--") || token == ";" { result += "\n" }
            last = key
            space = token == ","
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func compose() throws -> String {
        var quote: Character?
        var escape = false
        var parts = [String]()
        var token = ""
        for c in input {
            if escape {
                if !c.isNewline { token.append(c) }
                escape = false
            } else if c == "\\" && quote != "'" {
                escape = true
            } else if c == quote {
                quote = nil
            } else if quote != nil {
                token.append(c)
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c.isWhitespace {
                if !token.isEmpty {
                    parts.append(token)
                    token = ""
                }
            } else {
                token.append(c)
            }
        }
        if !token.isEmpty { parts.append(token) }
        guard quote == nil, !escape, parts.prefix(2).elementsEqual(["docker", "run"]) else {
            throw ToolIssue("请输入完整的 docker run 命令")
        }
        var args = parts.dropFirst(2)
        var service = [String: Any]()
        var name = "app"
        let keys = [
            "-p": "ports", "--publish": "ports", "-v": "volumes", "--volume": "volumes", "-e": "environment",
            "--env": "environment", "--env-file": "env_file", "--dns": "dns", "--label": "labels", "-l": "labels",
            "--add-host": "extra_hosts", "--cap-add": "cap_add", "--expose": "expose",
        ]
        let singles = [
            "--restart": "restart", "--network": "network_mode", "-w": "working_dir", "--workdir": "working_dir",
            "--name": "container_name", "-u": "user", "--user": "user", "--hostname": "hostname",
            "--entrypoint": "entrypoint",
        ]
        while let arg = args.first, arg.hasPrefix("-") {
            args = args.dropFirst()
            let pair = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let flag = pair[0]
            if ["--detach", "-d"].contains(flag) { continue }
            if ["-it", "-i", "-t", "-dit", "--tty", "--interactive"].contains(flag) {
                if flag.contains("i") { service["stdin_open"] = true }
                if flag != "--interactive" && flag.contains("t") { service["tty"] = true }
                continue
            }
            if ["--privileged", "--read-only"].contains(flag) {
                service[flag == "--privileged" ? "privileged" : "read_only"] = true
                continue
            }
            guard let value = pair.count == 2 ? pair.last : args.popFirst() else { throw ToolIssue("缺少选项值") }
            if let key = keys[flag] {
                service[key] = (service[key] as? [String] ?? []) + [value]
            } else if let key = singles[flag] {
                service[key] = value
                if flag == "--name" { name = value }
            } else {
                throw ToolIssue("暂不支持选项 \(flag)，未生成不完整配置")
            }
        }
        guard let image = args.popFirst() else { throw ToolIssue("缺少镜像名称") }
        service["image"] = image
        if !args.isEmpty { service["command"] = Array(args) }
        return try Yams.dump(object: ["services": [name: service]], allowUnicode: true, sortKeys: true)
    }

    private func cron() throws -> String {
        let value = [trimmed, "*/5 * * * *", "0 0 * * *", "0 0 * * 1", "0 0 1 * *"][action]
        let fields = value.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { throw ToolIssue("需要五个 Cron 字段") }
        let ranges = [0...59, 0...23, 1...31, 1...12, 0...7]
        let names = ["分钟", "小时", "日期", "月份", "星期"]
        let rows = try fields.enumerated().map { i, field in
            let parts = try field.split(separator: ",", omittingEmptySubsequences: false).map { p -> String in
                let step = p.split(separator: "/", omittingEmptySubsequences: false)
                let span = step[0].split(separator: "-", omittingEmptySubsequences: false)
                let values = span.compactMap { Int($0) }
                guard step.count <= 2, let delta = Int(step.count == 2 ? String(step[1]) : "1"), delta > 0,
                    step[0] == "*"
                        || (span.count <= 2 && values.count == span.count && values.allSatisfy(ranges[i].contains)
                            && values.first! <= values.last!)
                else {
                    throw ToolIssue("请检查\(names[i])字段")
                }
                let content = step[0] == "*" ? "任意" : span.joined(separator: " 至 ")
                return content + (step.count == 2 ? "，每 \(delta) 个单位" : "")
            }
            return names[i] + "  " + parts.joined(separator: "、")
        }
        return value + "\n\n" + rows.joined(separator: "\n") + "\n星期日为 0 或 7，日期和星期均有限制时匹配其中之一。"
    }
}
