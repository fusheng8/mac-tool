import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ToolColor: CustomStringConvertible {
    let r: Double, g: Double, b: Double
    init(_ s: String) throws {
        let raw = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("rgb") || raw.hasPrefix("hsl") {
            let p = raw.split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
            guard !raw.contains("-"), p.count == 3, p.allSatisfy(\.isFinite) else { throw ToolIssue() }
            if raw.hasPrefix("rgb") {
                guard p.allSatisfy({ (0...255).contains($0) }) else { throw ToolIssue() }
                r = p[0] / 255
                g = p[1] / 255
                b = p[2] / 255
            } else {
                guard p[0] <= 360, p[1] <= 100, p[2] <= 100 else { throw ToolIssue() }
                let h = p[0] / 30
                let l = p[2] / 100
                let a = p[1] / 100 * min(l, 1 - l)
                func channel(_ n: Double) -> Double {
                    let k = (n + h).truncatingRemainder(dividingBy: 12)
                    return l - a * max(-1, min(k - 3, 9 - k, 1))
                }
                r = channel(0)
                g = channel(8)
                b = channel(4)
            }
        } else {
            var hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            let data = try Data(toolHex: hex)
            guard data.count == 3 else { throw ToolIssue("需要 RGB、HSL 或三位、六位 HEX") }
            r = Double(data[0]) / 255
            g = Double(data[1]) / 255
            b = Double(data[2]) / 255
        }
    }
    var channels: [Int] { [r, g, b].map { Int(($0 * 255).rounded()) } }
    var hex: String { "#" + channels.map { String(format: "%02X", $0) }.joined() }
    var description: String {
        let hi = max(r, g, b)
        let lo = min(r, g, b)
        let d = hi - lo
        let l = (hi + lo) / 2
        let angle = d == 0 ? 0 : hi == r ? (g - b) / d : hi == g ? (b - r) / d + 2 : (r - g) / d + 4
        let hue = Int((angle * 60 + 360).rounded()) % 360
        func pct(_ n: Double) -> String { "\(Int((n*100).rounded()))%" }
        let cmyk = ([r, g, b].map { pct(hi == 0 ? 0 : (hi - $0) / hi) } + [pct(1 - hi)]).joined(separator: ", ")
        return
            "HEX   \(hex)\nRGB   \(channels)\nHSL   \(hue)°, \(pct(d==0 ? 0:d/(1-abs(2*l-1)))), \(pct(l))\nHSV   \(hue)°, \(pct(hi==0 ? 0:d/hi)), \(pct(hi))\nCMYK  \(cmyk)"
    }
}

extension NativeTool {
    func graphic() throws -> ToolResult {
        let fg = try ToolColor(self["前景"])
        let bg = try ToolColor(self["背景"])
        if id == "svg" {
            let w = try number("宽", 1...16384)
            let h = try number("高", 1...16384)
            let size = try number("字号")
            let label = input.isEmpty ? "\(w) × \(h)" : input.htmlEscaped
            let svg = """
                <svg xmlns="http://www.w3.org/2000/svg" width="\(w)" height="\(h)">
                  <rect width="100%" height="100%" fill="\(bg.hex)"/>
                  <text x="50%" y="50%" dominant-baseline="central" text-anchor="middle" font-family="sans-serif" font-size="\(size)" fill="\(fg.hex)">\(label)</text>
                </svg>
                """
            let data = Data(svg.utf8)
            if action == 1 {
                return ToolResult("data:image/svg+xml;base64," + data.base64EncodedString(), preview: data)
            }
            return ToolResult(svg, ext: "svg", preview: data)
        }
        var content = input
        if id == "wifi" {
            func esc(_ s: String) -> String { s.map { "\\;,\":".contains($0) ? "\\\($0)" : String($0) }.joined() }
            content = "WIFI:T:\(self["类型"]);S:\(esc(input));P:\(esc(self["密码"]));H:\(self["隐藏"]=="是");;"
        }
        let size = try number("像素宽度", 64...4096)
        let margin = try number("留白", 0...64)
        guard !input.isEmpty, content.utf8.count < 3000,
            let qr = CIFilter(
                name: "CIQRCodeGenerator",
                parameters: ["inputMessage": Data(content.utf8), "inputCorrectionLevel": self["容错"]])?.outputImage
        else { throw ToolIssue("二维码内容为空或过长") }
        let side = Int(qr.extent.width)
        let full = side + 2 * margin
        guard side > 0, full <= size else { throw ToolIssue("请增大图片宽度") }
        var mask = [UInt8](repeating: 0, count: side * side)
        // The source is a small module grid. Software rendering also works on
        // headless Macs without a Metal-backed image context.
        let context = CIContext(options: [.useSoftwareRenderer: true])
        context.render(
            qr, toBitmap: &mask, rowBytes: side, bounds: qr.extent, format: .L8,
            colorSpace: CGColorSpaceCreateDeviceGray())
        guard mask.contains(where: { $0 < 128 }), mask.contains(where: { $0 >= 128 }) else {
            throw ToolIssue("二维码渲染失败")
        }
        let scale = size / full
        let origin = (size - side * scale) / 2
        guard
            let canvas = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ToolIssue() }
        canvas.setFillColor(red: bg.r, green: bg.g, blue: bg.b, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: size, height: size))
        canvas.setFillColor(red: fg.r, green: fg.g, blue: fg.b, alpha: 1)
        var path = ""
        for y in 0..<side {
            for x in 0..<side where mask[y * side + x] < 128 {
                canvas.fill(
                    CGRect(x: origin + x * scale, y: origin + (side - 1 - y) * scale, width: scale, height: scale))
                if action == 1 { path += "M\(x+margin) \(y+margin)h1v1h-1Z" }
            }
        }
        let data = NSMutableData()
        guard let image = canvas.makeImage(),
            let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ToolIssue() }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ToolIssue() }
        if action == 1 {
            let svg =
                "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size)\" height=\"\(size)\" viewBox=\"0 0 \(full) \(full)\" shape-rendering=\"crispEdges\"><rect width=\"100%\" height=\"100%\" fill=\"\(bg.hex)\"/><path fill=\"\(fg.hex)\" d=\"\(path)\"/></svg>"
            return ToolResult(svg, ext: "svg", preview: data as Data)
        }
        return ToolResult("", bytes: data as Data, ext: "png", preview: data as Data)
    }
}
