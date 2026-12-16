# 开发者工具

## 搜索与打开

运行包含此功能的 Mac助手后，按 ⌘ 空格，搜索「JSON 格式化」「Base64 文本编解码」「二维码生成」「UUID 生成器」或英文名。选中带有「Mac助手」的结果并回车，应用打开相应工具。第一次索引可能需要一些时间。在「开发者工具」右上方可以手动更新 Spotlight 索引。系统是否展示条目及其排序取决于 macOS 的索引状态与搜索设置。

在控制中心按 ⌘K 搜索工具或端口。进入开发者工具后可按 ⌘F 搜索目录并用回车打开首项。工具页可切换「我的收藏」和「最近使用」，最近记录最多保留 12 个工具的标识。关闭窗口或离开工具时，输入和结果会被释放，正在进行的设备采集会停止。需要保留的内容请先复制或保存。

[Core Spotlight 打开事件](https://developer.apple.com/documentation/corespotlight/cssearchableitemactiontype)携带稳定标识。应用只从目录查找目标，外部链接也只能指定页面与工具，例如 `macassistant://open?page=developer&tool=json`。链接不接受脚本或任意文件操作。

## 原生实现与范围

按 [IT-Tools 工具目录](https://github.com/CorentinTh/it-tools/tree/d505845f918e946ec300af7b36efc107e2f66e9e/src/tools)核对了 86 个工具。使用 Swift、AppKit、自绘控件和本地计算独立实现。下表列出目录与链接所用标识，具体选项以本项目为准。


### 加密

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 随机令牌 | Token generator | `random-token` |
| 文本哈希 | Hash text | `digest` |
| Bcrypt 哈希与验证 | bcrypt | `bcrypt` |
| UUID 生成器 | UUID generator | `uuid` |
| ULID 生成器 | ULID generator | `ulid` |
| 文本加密与解密 | Encrypt decrypt | `cipher` |
| BIP39 助记词 | BIP39 mnemonic | `mnemonic` |
| HMAC 消息认证码 | HMAC generator | `hmac` |
| RSA 密钥对 | RSA key pair generator | `rsa` |
| 密码强度分析 | Password strength | `password` |
| PDF 签名检查 | PDF signature checker | `pdf` |

### 转换器

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 日期与时间戳 | Date time converter | `date` |
| 整数进制转换 | Integer base converter | `base` |
| 罗马数字转换 | Roman numerals | `roman` |
| Base64 文本编解码 | Base64 string converter | `base64` |
| Base64 文件转换 | Base64 file converter | `base64-file` |
| 颜色转换 | Color converter | `color` |
| 大小写与命名转换 | Case converter | `case` |
| 北约拼读字母 | Text to NATO alphabet | `nato` |
| 文本与二进制 | Text to binary | `binary` |
| Unicode 编解码 | Text to Unicode | `unicode` |
| YAML 转 JSON | YAML to JSON | `yaml-json` |
| YAML 转 TOML | YAML to TOML | `yaml-toml` |
| JSON 转 YAML | JSON to YAML | `json-yaml` |
| JSON 转 TOML | JSON to TOML | `json-toml` |
| 列表批量转换 | List converter | `list` |
| TOML 转 JSON | TOML to JSON | `toml-json` |
| TOML 转 YAML | TOML to YAML | `toml-yaml` |
| XML 转 JSON | XML to JSON | `xml-json` |
| JSON 转 XML | JSON to XML | `json-xml` |
| Markdown 转 HTML | Markdown to HTML | `markdown` |

### Web

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| URL 编解码 | URL encode decode | `url-codec` |
| HTML 实体转义 | HTML entities | `html` |
| URL 解析 | URL parser | `url` |
| 设备信息 | Device information | `device` |
| Basic Auth 生成器 | Basic authentication | `basic-auth` |
| 社交分享标签 | Open Graph meta tags | `meta` |
| 动态验证码 | OTP generator validator | `otp` |
| MIME 类型查询 | MIME types | `mime` |
| JWT 解析 | JWT parser | `jwt` |
| 键盘事件查看器 | Keycode information | `keyboard` |
| 网址短名生成 | Slugify string | `slug` |
| HTML 可视化编辑器 | HTML WYSIWYG editor | `editor` |
| User Agent 解析 | User agent parser | `ua` |
| HTTP 状态码 | HTTP status codes | `http` |
| JSON 差异比较 | JSON diff | `json-diff` |
| Outlook 安全链接解码 | Outlook SafeLink decoder | `safelink` |

### 图片和视频

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 二维码生成 | QR code generator | `qr` |
| Wi-Fi 二维码 | WiFi QR code | `wifi` |
| SVG 占位图 | SVG placeholder generator | `svg` |
| 摄像录制 | Camera recorder | `camera` |

### 开发

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| Git 命令速查 | Git cheatsheet | `git` |
| 随机端口生成 | Random port generator | `port` |
| Cron 表达式 | Crontab generator | `cron` |
| JSON 格式化 | JSON formatter | `json` |
| JSON 压缩 | JSON minify | `json-min` |
| JSON 转 CSV | JSON to CSV | `json-csv` |
| SQL 格式化 | SQL formatter | `sql` |
| 文件权限计算 | Chmod calculator | `chmod` |
| Docker Run 转 Compose | Docker run to Compose | `docker` |
| XML 格式化 | XML formatter | `xml` |
| YAML 格式化 | YAML formatter | `yaml` |
| 邮箱地址规范化 | Email normalizer | `email` |
| 正则表达式测试 | Regex tester | `regex` |
| 正则语法速查 | Regex cheatsheet | `regex-reference` |

### 网络

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| IPv4 子网计算 | IPv4 subnet calculator | `subnet` |
| IPv4 地址转换 | IPv4 address converter | `ipv4` |
| IPv4 范围展开 | IPv4 range expander | `range` |
| MAC 地址厂商查询 | MAC address lookup | `oui` |
| MAC 地址生成 | MAC address generator | `mac` |
| IPv6 本地地址生成 | IPv6 ULA generator | `ula` |

### 数学

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 数学表达式计算 | Math evaluator | `math` |
| 预计完成时间 | ETA calculator | `eta` |
| 百分比计算 | Percentage calculator | `percent` |

### 测量

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 秒表 | Chronometer stopwatch | `timer` |
| 温度单位换算 | Temperature converter | `temp` |
| 基准测试对比 | Benchmark builder | `benchmark` |

### 文本

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 占位文本生成 | Lorem ipsum generator | `lorem` |
| 文本统计 | Text statistics | `stats` |
| Emoji 选择器 | Emoji picker | `emoji` |
| 字符串脱敏 | String obfuscator | `mask` |
| 文本差异比较 | Text diff | `diff` |
| 数字缩略词 | Numeronym generator | `numeronym` |
| ASCII 艺术字 | ASCII art generator | `ascii` |

### 数据

| 工具 | 英文搜索词 | 链接标识 |
| --- | --- | --- |
| 电话号码解析 | Phone parser and formatter | `phone` |
| IBAN 校验与解析 | IBAN validator parser | `iban` |

## 使用限制

- 在本地处理文本、图像和所选文件。复制操作会写入系统剪贴板。向他人发送结果前请检查里面的口令、令牌、个人信息和网络名称。
- AES-GCM 使用独立的随机盐、PBKDF2 和认证加密。其他算法用于兼容性测试。密文使用本工具的封装格式，与其他站点或命令行默认格式没有互通保证。BIP39 使用英文词库。JWT 只解析字段。PDF 仅检查支持的分离式 CMS 签名覆盖的字节，并报告尾部未覆盖长度，未验证证书信任链、吊销状态或文档视觉真实性。
- JSON 排序会重新序列化数据。XML 与 JSON 互转用 `@属性` 和 `#text` 表示属性和文本，混排、注释和命名空间无法保证无损。XML 拒绝外部实体，YAML 限制锚点和别名。TOML 不支持 null。
- SQL 支持常用关键字排版。Docker 仅解析常用参数，未识别的选项会报错。Cron 支持五字段数字表达式与常用预设。正则采用 macOS 的 ICU 语法，样例生成针对常见字符组和数量限定。User Agent 按常见标记解析。HTML 导入支持基础文字样式，不运行脚本或加载外部图片。
- Markdown 可转换为 HTML，也可通过系统打印面板输出 PDF。相机使用 AVFoundation，需主动开启预览，麦克风默认关闭。权限被拒绝时可在「系统设置 → 隐私与安全性」中调整。
- 地址范围超过 65,536 个时显示等价 CIDR。端口生成器随机取值，查占用请用「端口管理」。号码、IBAN、OUI 和 MIME 使用本地数据或规则，不向在线服务核实归属。

## 维护

工具标识、名称、分类和关键词保存在 [catalog.txt](../Sources/MacToolApp/DeveloperTools/catalog.txt)。发布后保持标识稳定，以便收藏和 Spotlight 跳转继续有效。界面配置在 [NativeTool.swift](../Sources/MacToolApp/NativeTool.swift)，原生面板由 [DeveloperToolDocument.swift](../Sources/MacToolApp/DeveloperToolDocument.swift) 装配。设备访问和窗口生命周期由独立的相机视图管理。

SwiftPM 锁定 CryptoSwift、PhoneNumberKit、Yams、TOMLKit 和 swift-cmark。bcrypt 使用 Vapor 的 C 实现。二维码编码使用 [Nayuki QR Code generator 1.8.0](https://github.com/nayuki/QR-Code-generator/tree/v1.8.0/c) 的 MIT 许可 C 库，本地直接生成码点矩阵。许可文件随包写入 ThirdPartyLicenses。MIME、Emoji、FIGlet、OUI 和 BIP39 等静态数据见 [资源说明](../Sources/MacToolApp/DeveloperTools/Notices.txt)。

自动回归可运行 `swift test --filter DeveloperToolTests`。系统验收时另需在已运行的签名应用中确认 Spotlight 冷启动和已启动跳转、拒绝权限后的提示、拍照和录像保存。单元测试不会启动录制。
