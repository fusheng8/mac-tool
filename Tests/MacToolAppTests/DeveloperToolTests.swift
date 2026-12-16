import AppKit
import CoreImage
import XCTest

@testable import MacToolApp

final class DeveloperToolTests: XCTestCase {
    private func result(_ id: String, _ input: String? = nil, _ action: Int = 0, _ options: [String: String] = [:])
        throws -> String
    {
        var job = NativeTool(id)
        job.action = action
        if let input { job.input = input }
        job.options.merge(options) { _, v in v }
        return try job.run().text
    }

    func testCatalogSearchAndEverySpotlightDestination() throws {
        let all = DeveloperTool.all
        XCTAssertEqual(all.count, 86)
        XCTAssertEqual(Set(all.map(\.category)).count, 10)
        XCTAssertEqual(Set(all.map(\.spotlightID)).count, 86)
        for tool in all {
            let item = tool.searchItem
            XCTAssertEqual(DeveloperTool.spotlight(item.uniqueIdentifier), tool)
            XCTAssertEqual(item.attributeSet.title, tool.name)
            XCTAssertTrue(item.attributeSet.keywords?.contains(tool.english) == true)
            XCTAssertTrue(tool.matches(tool.name))
            XCTAssertTrue(tool.matches(tool.english))
            XCTAssertTrue(tool.matches(tool.id))
        }
        XCTAssertNil(DeveloperTool.spotlight("developer.tool.unknown"))
        XCTAssertNil(DeveloperTool.spotlight("json"))
        XCTAssertEqual(DeveloperTool.search("JSON").first?.id, "json")
        XCTAssertEqual(DeveloperTool.search("二维码").first?.id, "qr")
        XCTAssertTrue(ControlCenterRoute.matches("BIP39").contains(.developer))
    }

    func testEveryDefaultSample() throws {
        for tool in DeveloperTool.all {
            let form = ToolForm(tool.id)
            if ["device", "editor", "timer", "camera", "keyboard"].contains(tool.id) { continue }
            XCTAssertFalse(form.commands.isEmpty, tool.id)
            guard form.runOnOpen else { continue }
            do {
                let output = try NativeTool(tool.id).run()
                XCTAssertTrue(!output.text.isEmpty || output.preview != nil, tool.id)
            } catch { XCTFail("\(tool.id) \(error)") }
        }
    }

    func testKnownCryptoVectors() throws {
        XCTAssertEqual(RIPEMD160.hash(Data()).toolHex, "9c1185a5c5e9fc54612808977ee8f548b2258d31")
        XCTAssertEqual(RIPEMD160.hash(Data("message digest".utf8)).toolHex, "5d0689ef49d2fae572b881b123a85ffa21595f36")
        XCTAssertTrue(
            try result("digest", "abc").contains("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertTrue(
            try result("hmac", "The quick brown fox jumps over the lazy dog", 0, ["密钥": "key"]).contains(
                "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8"))
        let entropy = String(repeating: "0", count: 32)
        let phrase = String(repeating: "abandon ", count: 11) + "about"
        XCTAssertEqual(try result("mnemonic", entropy, 1), phrase)
        XCTAssertEqual(try result("mnemonic", phrase, 2), entropy)
        XCTAssertThrowsError(try result("mnemonic", String(repeating: "abandon ", count: 12), 2))
        var job = NativeTool("otp")
        job.options["Base32 密钥"] = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        job.options["位数"] = "8"
        XCTAssertTrue(try job.otp(at: Date(timeIntervalSince1970: 59)).hasPrefix("94287082"))
        XCTAssertEqual(
            try result("uuid", nil, 0, ["版本": "v5", "v3 / v5 名称": "www.widgets.com"]),
            "21f7f8de-8051-5b89-8680-0195ef798b6a")
        for v in ["v1", "v3", "v4", "v5", "v7", "nil"] {
            XCTAssertNotNil(try UUID(uuidString: result("uuid", nil, 0, ["版本": v])))
        }
        XCTAssertEqual(try result("ulid").count, 26)
        XCTAssertTrue(try result("rsa").contains("BEGIN RSA PRIVATE KEY"))
    }

    func testCipherAndBcrypt() throws {
        for name in try XCTUnwrap(ToolForm("cipher").options.last).values {
            let options = ["算法": name, "密钥": "一组测试数据"]
            let encrypted = try result("cipher", "原生 · Swift", 0, options)
            XCTAssertEqual(try result("cipher", encrypted, 1, options), "原生 · Swift", name)
            XCTAssertThrowsError(try result("cipher", encrypted, 1, ["算法": name, "密钥": "other"]))
        }
        let hash = try result("bcrypt", nil, 0, ["成本": "4", "密码": "abc"])
        XCTAssertEqual(try result("bcrypt", hash, 1, ["密码": "abc"]), "匹配")
        XCTAssertEqual(try result("bcrypt", hash, 1, ["密码": "def"]), "不匹配")
        XCTAssertThrowsError(try result("bcrypt", "malformed", 1))
        XCTAssertThrowsError(try result("pdf"))
        XCTAssertTrue(try result("password", nil, 0, ["密码": "test"]).contains("bits"))
    }

    func testTextAndFileRoundTrips() throws {
        for name in ["base64", "url-codec", "html", "binary", "unicode"] {
            let s = "你 + & /🚀"
            XCTAssertEqual(try result(name, result(name, s), 1), s, name)
        }
        let header = try result("basic-auth", nil, 0, ["用户名": "a", "密码": "b:c"])
        XCTAssertTrue(try result("basic-auth", header, 1).contains("b:c"))
        var fileTool = NativeTool("base64-file")
        fileTool.file = DeveloperTool.directory.appendingPathComponent("catalog.txt")
        fileTool.input = try fileTool.run().text
        fileTool.action = 1
        XCTAssertEqual(try fileTool.run().bytes, try Data(contentsOf: XCTUnwrap(fileTool.file)))
        XCTAssertTrue(try result("regex", "2026", 1, ["正则表达式": "[0-9]{4}"]).count >= 4)
        XCTAssertThrowsError(try result("regex", "abc", 0, ["正则表达式": "["]))
        XCTAssertTrue(try result("iban").contains("校验通过"))
        XCTAssertTrue(try result("phone").contains("+8613800001234"))
        XCTAssertTrue(try result("oui").contains("Apple"))
        XCTAssertTrue(try result("ascii").contains("_"))
    }

    func testDocumentFormatsAndInvalidCases() throws {
        let json = #"{"z":1,"a":["\"xx","Mac助手",true]}"#
        XCTAssertEqual(try result("json-min", result("json", json)), json)
        for kind in ["yaml", "toml"] {
            let converted = try result("json-" + kind, json)
            let roundTrip = try result(kind + "-json", converted)
            XCTAssertEqual(
                try NativeTool.parseJSON(roundTrip) as? NSDictionary, try NativeTool.parseJSON(json) as? NSDictionary)
        }
        XCTAssertTrue(try result("json-csv", #"[{"x":"a,b"}]"#).contains("\"a,b\""))
        XCTAssertTrue(
            try result("xml-json", result("json-xml", #"{"root":{"@id":"a","n":["1","2"]}}"#)).contains("\"@id\""))
        XCTAssertThrowsError(try result("xml", "<!DOCTYPE r SYSTEM 'file:///tmp/does-not-exist'><r/>"))
        XCTAssertThrowsError(try result("yaml", "a: &y [*y]"))
        XCTAssertThrowsError(try result("json", "{]"))
        XCTAssertThrowsError(try result("docker", "docker run --bad-option test"))
        XCTAssertTrue(try result("docker").contains("8080:80"))
        XCTAssertTrue(try result("sql", "select 'from where' from t").contains("'from where'\nFROM"))
        XCTAssertTrue(try result("markdown").contains("<strong>本地</strong>"))
        XCTAssertTrue(try result("cron", nil, 1).contains("*/5"))
        XCTAssertThrowsError(try result("cron", "60 12 * * *"))
        XCTAssertEqual(try result("math"), "13")
        XCTAssertEqual(try result("math", "-2^2 + 2^3^2"), "508")
        XCTAssertThrowsError(try result("math", "sqrt(-1)"))
        XCTAssertThrowsError(try result("math", "1/0"))
        XCTAssertTrue(try result("subnet", "0.0.0.0/0").contains("4294967296"))
        XCTAssertTrue(try result("subnet", "255.255.255.255/32").contains("可用数  1"))
        XCTAssertTrue(
            try result("range", nil, 0, ["起始地址": "0.0.0.0", "结束地址": "255.255.255.255"]).contains("0.0.0.0/0"))
        XCTAssertThrowsError(try result("ipv4", "10.0.0.256"))
    }

    func testQRCodeIsReadable() throws {
        let detector = try XCTUnwrap(
            CIDetector(
                ofType: CIDetectorTypeQRCode, context: CIContext(options: [.useSoftwareRenderer: true]),
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        for id in ["qr", "wifi"] {
            var job = NativeTool(id)
            job.options["密码"] = "a;b"
            job.options["像素宽度"] = "640"
            let png = try XCTUnwrap(job.run().preview)
            let image = try XCTUnwrap(CIImage(data: png))
            let expected = id == "qr" ? job.input : "WIFI:T:WPA;S:Wi-Fi;P:a\\;b;H:false;;"
            // Read the actual PNG payload even when the VM has no hardware barcode detector.
            XCTAssertEqual(try decodeFixtureQR(png), expected)
            if let code = detector.features(in: image).first as? CIQRCodeFeature {
                XCTAssertEqual(code.messageString, expected)
            }
            job.action = 1
            XCTAssertTrue(try job.run().text.hasPrefix("<svg"))
        }
    }

    // These fixtures are single-block QR versions 2 and 3, level M.
    // Read the format mask and traverse data columns independently of the renderer.
    private func decodeFixtureQR(_ png: Data) throws -> String {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = image.width
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: width,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: width))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let border = try XCTUnwrap((0..<width * width).first { pixels[$0] < 128 }) % width
        let end = try XCTUnwrap((border..<width).first { pixels[border * width + $0] >= 128 })
        let scale = (end - border) / 7
        guard scale > 0 else { throw ToolIssue("Invalid QR finder") }
        let n = (width - 2 * border) / scale
        guard [25, 29].contains(n) else { throw ToolIssue("Unexpected QR size \(n)") }
        func dark(_ x: Int, _ y: Int) -> Bool {
            pixels[(border + y * scale + scale / 2) * width + border + x * scale + scale / 2] < 128
        }
        var format = 0
        for x in [0, 1, 2, 3, 4, 5, 7, 8] { format = format * 2 + (dark(x, 8) ? 1 : 0) }
        for y in [7, 5, 4, 3, 2, 1, 0] { format = format * 2 + (dark(8, y) ? 1 : 0) }
        let decoded = format ^ 0x5412
        XCTAssertEqual(decoded >> 13, 0)
        let mask = (decoded >> 10) & 7
        func invert(_ x: Int, _ y: Int) -> Bool {
            let product = x * y
            switch mask {
            case 0: return (x + y) % 2 == 0
            case 1: return y % 2 == 0
            case 2: return x % 3 == 0
            case 3: return (x + y) % 3 == 0
            case 4: return (y / 2 + x / 3) % 2 == 0
            case 5: return product % 2 + product % 3 == 0
            case 6: return (product % 2 + product % 3) % 2 == 0
            default: return ((x + y) % 2 + product % 3) % 2 == 0
            }
        }
        var bits = [Int]()
        var right = n - 1
        var up = true
        while right > 0 {
            if right == 6 { right -= 1 }
            for line in 0..<n {
                let y = up ? n - 1 - line : line
                for x in [right, right - 1] {
                    if x == 6 || y == 6 || (x < 9 && y < 9) || (x >= n - 8 && y < 9)
                        || (y >= n - 8 && x < 9) || (abs(x - n + 7) <= 2 && abs(y - n + 7) <= 2)
                    {
                        continue
                    }
                    bits.append(dark(x, y) != invert(x, y) ? 1 : 0)
                }
            }
            up.toggle()
            right -= 2
        }
        var cursor = 0
        func read(_ count: Int) throws -> Int {
            guard cursor + count <= bits.count else { throw ToolIssue("QR payload truncated") }
            defer { cursor += count }
            return bits[cursor..<cursor + count].reduce(0) { $0 * 2 + $1 }
        }
        let symbols = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:".utf8)
        var payload = [UInt8]()
        while true {
            switch try read(4) {
            case 0: return String(decoding: payload, as: UTF8.self)
            case 2:
                let count = try read(9)
                for _ in 0..<(count / 2) {
                    let pair = try read(11)
                    guard pair < 45 * 45 else { throw ToolIssue("Invalid QR pair") }
                    payload.append(symbols[pair / 45])
                    payload.append(symbols[pair % 45])
                }
                if count % 2 == 1 {
                    let last = try read(6)
                    guard last < 45 else { throw ToolIssue("Invalid QR symbol") }
                    payload.append(symbols[last])
                }
            case 4:
                let count = try read(8)
                for _ in 0..<count { payload.append(UInt8(try read(8))) }
            default: throw ToolIssue("Unexpected QR encoding")
            }
        }
    }

    @MainActor func testMountEveryNativeDocument() throws {
        _ = NSApplication.shared
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 810, height: 520), styleMask: [.titled], backing: .buffered,
            defer: false)
        host.isReleasedWhenClosed = false
        for tool in DeveloperTool.all {
            let page = DeveloperToolDocument(tool: tool)
            host.contentView = page.view
            page.load()
            host.layoutIfNeeded()
            XCTAssertFalse(page.view.hasHorizontalScroller, tool.id)
            XCTAssertLessThanOrEqual(
                page.view.documentView?.bounds.width ?? .infinity, page.view.bounds.width + 1, tool.id)
            host.contentView = nil
            page.close()
        }
        XCTAssertEqual(try NativeHTML.decode("<b>Mac &amp; Swift</b><script>x</script>").string, "Mac & Swift")
    }
}
