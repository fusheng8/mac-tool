import Foundation

struct ToolOption: Sendable {
    let title: String
    let values: [String]
    let initial: String
    let secret: Bool
    init(_ title: String, _ initial: String = "", secret: Bool = false) {
        self.title = title
        self.initial = initial
        self.secret = secret
        values = []
    }
    init(_ title: String, _ values: [String]) {
        self.title = title
        self.values = values
        self.initial = values.first ?? ""
        self.secret = false
    }
}

struct ToolForm {
    var input: String? = ""
    var label = "输入"
    var second: String?
    var secondLabel = "对比内容"
    var options: [ToolOption] = []
    var commands = ["转换"]
    var hint = ""
    var file = false
    var runOnOpen = true

    init(_ id: String) {
        let count = ToolOption("数量", "1")
        let password = ToolOption("密钥", secret: true)
        let encoding = ToolOption("输出", ["Hex", "Base64", "Binary"])
        let indent = ToolOption("缩进", ["2", "4", "8", "1"])
        let sort = ToolOption("键顺序", ["原顺序", "排序"])
        let reversible = ["编码", "解码"]
        switch id {
        case "random-token":
            input = nil
            commands = ["生成"]
            options = [
                .init("长度", "32"), count, .init("字符集", ["字母和数字", "包含符号", "数字", "小写", "大写", "自定义"]), .init("自定义字符"),
            ]
        case "digest", "hmac":
            input = "Mac助手"
            commands = ["计算"]
            options = id == "digest" ? [encoding] : [password, encoding]
        case "bcrypt":
            label = "待校验哈希"
            options = [.init("密码", secret: true), .init("成本", "10")]
            commands = ["生成哈希", "校验"]
            runOnOpen = false
        case "uuid":
            input = nil
            options = [
                .init("版本", ["v4", "v1", "v3", "v5", "v7", "nil"]), count, .init("格式", ["小写", "大写", "紧凑"]),
                .init("v3 / v5 名称", "example.org"), .init("命名空间", "6ba7b810-9dad-11d1-80b4-00c04fd430c8"),
            ]
            commands = ["生成"]
        case "ulid":
            input = nil
            options = [count, .init("格式", ["大写", "小写"])]
            commands = ["生成"]
        case "cipher":
            options = [password, .init("算法", ["AES-GCM", "AES", "DES", "TripleDES", "RC4", "Rabbit"])]
            commands = ["加密", "解密"]
            hint = "使用本工具的密文格式，建议选择 AES-GCM"
            runOnOpen = false
        case "mnemonic":
            options = [.init("单词数", ["12", "15", "18", "21", "24"])]
            label = "英文助记词或十六进制熵"
            runOnOpen = false
            commands = ["随机生成", "熵转助记词", "校验并提取熵"]
        case "rsa":
            input = nil
            options = [.init("密钥位数", ["2048", "3072", "4096"])]
            commands = ["生成 PEM 密钥对"]
            runOnOpen = false
        case "password":
            input = nil
            options = [.init("密码", secret: true), .init("每秒尝试次数", "1000000000")]
            commands = ["分析"]
            hint = "按均匀随机字符估算，常见词或重复组合会降低实际强度"
            runOnOpen = false
        case "pdf":
            input = nil
            file = true
            runOnOpen = false
            commands = ["校验 PDF 签名"]
            hint = "离线检查，未查询证书吊销状态"
        case "otp":
            input = nil
            runOnOpen = false
            commands = ["生成动态码", "验证", "生成密钥"]
            options = [
                .init("Base32 密钥", secret: true), .init("摘要", ["SHA1", "SHA256", "SHA512"]), .init("位数", ["6", "8"]),
                .init("周期（秒）", "30"), .init("待验证码"),
            ]
        case "date":
            input = String(Int(Date().timeIntervalSince1970))
            label = "时间戳或日期"
            commands = ["转换", "当前时间"]
        case "base":
            input = "255"
            options = [.init("输入进制", "10"), .init("目标进制", "16")]
        case "roman": input = "2026"
        case "base64":
            input = "你好，Mac"
            commands = reversible
            options = [.init("格式", ["标准", "URL 安全"])]
        case "base64-file":
            file = true
            runOnOpen = false
            label = "Base64 或 Data URI"
            commands = ["编码文件", "解码为文件"]
        case "color":
            input = "#007AFF"
            label = "HEX、RGB 或 HSL"
            commands = ["转换", "取色"]
        case "case": input = "Mac Assistant tools"
        case "nato", "unicode", "binary", "url-codec", "html":
            input = "Mac & Tools"
            commands = reversible
            if id == "unicode" { options = [.init("码点格式", ["U+", "\\u", "十进制"])] }
            if id == "url-codec" { options = [.init("范围", ["参数", "完整 URL"])] }
        case "list":
            input = "dog\nbird\ncat\ndog"
            options = [
                .init("输入分隔", "\\n"), .init("输出分隔", ", "), .init("前缀"), .init("后缀"),
                .init("排序", ["原顺序", "升序", "降序", "逆序", "打乱"]), .init("重复项", ["保留", "去重"]),
            ]
        case "temp":
            input = "25"
            options = [.init("输入单位", NativeTool.units.map(\.0))]
        case "sql":
            input = "select name, count(*) from tools where active = 1 group by name;"
            commands = ["格式化"]
            options = [indent, .init("关键词", ["大写", "小写", "原样"])]
        case "docker": input = "docker run -d -p 8080:80 --name site nginx:alpine"
        case "cron":
            input = "0 9 * * 1-5"
            label = "分 时 日 月 星期"
            commands = ["解析", "每 5 分钟", "每天零点", "每周一", "每月初"]
        case "json", "json-min", "json-csv", "xml", "yaml", "yaml-json", "yaml-toml", "json-toml", "json-yaml",
            "toml-json", "toml-yaml", "xml-json", "json-xml":
            options = [indent, sort]
            if id.hasPrefix("yaml") {
                input = "hello: Mac助手\ncount: 2"
            } else if id.hasPrefix("xml") {
                input = "<root><hello>Mac助手</hello><count>2</count></root>"
            } else if id.hasPrefix("toml") {
                input = "hello = \"Mac助手\"\ncount = 2"
            } else if id == "json-csv" {
                input = "[{\"hello\":\"Mac助手\",\"count\":2}]"
                options = [.init("分隔符", [",", ";", "Tab"])]
            } else {
                input = "{\"hello\":\"Mac助手\",\"count\":2}"
            }
        case "markdown":
            input = "# Mac助手\n\n**本地**预览"
            commands = ["转换", "打印 / PDF"]
        case "editor":
            input = "选中文字后设置样式"
            label = "富文本编辑"
            commands = ["生成 HTML", "粗体", "斜体", "下划线", "导入 HTML"]
        case "url", "safelink": input = "https://example.org:8080/docs?url=https%3A%2F%2Fexample.com#page"
        case "device":
            input = nil
            commands = ["刷新"]
        case "basic-auth":
            options = [.init("用户名"), .init("密码", secret: true)]
            commands = ["生成请求头", "解码"]
            label = "已有 Basic 字段"
            runOnOpen = false
        case "meta":
            label = "描述"
            input = "Mac 助手"
            options = [
                .init("标题", "Mac助手"), .init("URL"), .init("图片"), .init("站点"),
                .init("类型", ["website", "article", "video", "profile"]),
                .init("卡片", ["summary", "summary_large_image", "player", "app"]),
            ]
        case "mime":
            input = "json"
            label = "扩展名或 MIME 类型"
        case "jwt":
            input = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJkZW1vIn0."
            hint = "仅解码，不验证签名"
        case "keyboard":
            input = nil
            commands = []
            runOnOpen = false
            hint = "点击按键区域后按键，仅在这个窗口内响应"
        case "slug":
            input = "A Quick Start!"
            options = [.init("连接符", "-")]
        case "ua":
            input = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/17.0 Safari/605.1.15"
        case "http", "git", "regex-reference", "emoji":
            label = "关键词"
            commands = ["搜索"]
        case "json-diff", "diff":
            input = id == "diff" ? "hello" : "{\"n\":1}"
            second = id == "diff" ? "hello world" : "{\"n\":2}"
            commands = ["比较"]
            options = [.init("粒度", ["行", "词", "字符"])]
        case "qr", "wifi":
            input = id == "qr" ? "https://example.org" : "Wi-Fi"
            label = id == "qr" ? "内容" : "网络名称"
            options = [
                .init("像素宽度", "320"), .init("留白", "4"), .init("容错", ["M", "L", "Q", "H"]), .init("前景", "#142536"),
                .init("背景", "#FFFFFF"),
            ]
            if id == "wifi" {
                options += [
                    .init("密码", secret: true), .init("类型", ["WPA", "WEP", "nopass"]), .init("隐藏", ["否", "是"]),
                ]
            }
            commands = ["生成 PNG", "生成 SVG"]
        case "svg":
            label = "自定义文字"
            options = [
                .init("宽", "600"), .init("高", "240"), .init("字号", "32"), .init("前景", "#FFFFFF"), .init("背景", "#65758A"),
            ]
            commands = ["生成 SVG", "生成 Data URI"]
        case "camera":
            input = nil
            commands = []
            runOnOpen = false
        case "port":
            input = nil
            options = [.init("最小值", "1024"), .init("最大值", "65535"), count]
            commands = ["生成"]
            hint = "随机取值，不检测占用"
        case "chmod":
            input = "755"
            label = "八进制权限"
            commands = ["解析", "生成"]
            options = ["所有者", "所属组", "其他用户"].map { .init($0, NativeTool.permissions) }
        case "email":
            input = "Demo.Name+news@gmail.com"
            options = [.init("加号标签", ["移除", "保留"])]
        case "regex":
            input = "Mac 2026"
            options = [.init("正则表达式", "[a-z]+"), .init("标志", "gi")]
            commands = ["测试", "生成样例"]
        case "subnet": input = "192.168.1.20/24"
        case "ipv4": input = "127.0.0.1"
        case "range":
            input = nil
            options = [.init("起始地址", "192.168.1.1"), .init("结束地址", "192.168.1.10")]
        case "oui": input = "00:1B:63:00:00:00"
        case "mac":
            input = nil
            options = [count, .init("固定前缀"), .init("分隔符", [":", "-", "无"]), .init("格式", ["大写", "小写"])]
            commands = ["生成"]
        case "ula":
            input = nil
            options = [.init("子网 ID", "0001")]
            commands = ["生成"]
        case "math":
            input = "sqrt(144) + sin(pi / 2)"
            commands = ["计算"]
        case "eta":
            input = nil
            options = [.init("已完成", "30"), .init("总量", "100"), .init("已用秒数", "60")]
            commands = ["计算"]
        case "percent":
            input = nil
            options = [.init("数值 A", "20"), .init("数值 B", "80")]
            commands = ["计算"]
        case "timer":
            input = nil
            commands = ["开始 / 暂停", "计次", "重置"]
            runOnOpen = false
        case "benchmark":
            input = "A: 210,220,200\nB: 160,180,170"
            options = [.init("单位", "ms")]
        case "lorem":
            input = nil
            options = [.init("段落", "3"), .init("每段词数", "50"), .init("格式", ["文本", "HTML"])]
            commands = ["生成"]
        case "stats": input = "Mac助手 · Hello world"
        case "mask":
            input = "13800001234"
            options = [.init("保留开头", "3"), .init("保留结尾", "4"), .init("替换字符", "*")]
        case "numeronym": input = "internationalization localization"
        case "ascii":
            input = "Mac"
            options = [.init("字体", NativeTool.fontNames), .init("宽度", "88")]
        case "phone":
            input = "+86 138 0000 1234"
            options = [.init("地区", "CN")]
        case "iban": input = "GB82 WEST 1234 5698 7654 32"
        default:
            commands = []
            runOnOpen = false
        }
    }
}

struct ToolIssue: LocalizedError {
    let message: String
    init(_ text: String = "请检查输入格式") { message = text }
    var errorDescription: String? { message }
}

struct ToolResult: Sendable {
    let text: String
    var bytes: Data?
    var ext: String = "txt"
    var preview: Data?
    init(_ text: String, bytes: Data? = nil, ext: String = "txt", preview: Data? = nil) {
        self.text = text
        self.bytes = bytes
        self.ext = ext
        self.preview = preview
    }
}

struct NativeTool: Sendable {
    let id: String
    var input: String
    var other: String
    var options: [String: String]
    var action: Int
    var file: URL?
    init(_ id: String, form: ToolForm? = nil) {
        let f = form ?? ToolForm(id)
        self.id = id
        input = f.input ?? ""
        other = f.second ?? ""
        options = Dictionary(uniqueKeysWithValues: f.options.map { ($0.title, $0.initial) })
        action = 0
    }
    subscript(_ key: String) -> String { options[key] ?? "" }
    var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    func number(_ key: String, _ range: ClosedRange<Int> = 1...1000) throws -> Int {
        guard let n = Int(self[key]), range.contains(n) else {
            throw ToolIssue("\(key)需要在 \(range.lowerBound) 到 \(range.upperBound) 之间")
        }
        return n
    }
    func repeated(_ generate: () throws -> String) throws -> String {
        try (0..<number("数量")).map { _ in try generate() }.joined(separator: "\n")
    }
    static func resource<T: Decodable>(_ name: String) throws -> T {
        try JSONDecoder().decode(
            T.self, from: Data(contentsOf: DeveloperTool.directory.appendingPathComponent(name + ".json")))
    }
    func run() throws -> ToolResult {
        try Task.checkCancellation()
        guard input.utf8.count <= 8_388_608 || id == "base64-file",
            options.values.allSatisfy({ $0.utf8.count <= 16_384 })
        else { throw ToolIssue("输入过大，请拆分后处理") }
        switch id {
        case "random-token", "digest", "bcrypt", "uuid", "ulid", "cipher", "mnemonic", "hmac", "rsa", "password", "pdf",
            "otp":
            return try ToolResult(security())
        case "date", "base", "roman", "base64", "base64-file", "color", "case", "nato", "binary", "unicode", "list",
            "temp":
            return try converted()
        case "yaml-json", "yaml-toml", "json-yaml", "json-toml", "toml-json", "toml-yaml", "xml-json", "json-xml",
            "json", "json-min", "json-csv", "sql", "xml", "yaml", "docker", "cron", "markdown":
            return try document()
        case "subnet", "ipv4", "range", "oui", "mac", "ula": return try ToolResult(network())
        case "math", "eta", "percent", "benchmark", "lorem", "stats", "emoji", "mask", "numeronym", "ascii", "phone",
            "iban":
            return try ToolResult(measure())
        case "qr", "wifi", "svg": return try graphic()
        default: return try ToolResult(textUtility())
        }
    }
}
