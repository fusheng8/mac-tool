import Foundation

extension NativeTool {
    private func address(_ value: String) throws -> UInt32 {
        let text = value.lowercased()
        if text.hasPrefix("0x"), let n = UInt32(text.dropFirst(2), radix: 16) { return n }
        if text.hasPrefix("0b"), let n = UInt32(text.dropFirst(2), radix: 2) { return n }
        if let n = UInt32(text) { return n }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { throw ToolIssue("请输入有效 IPv4 地址") }
        return try parts.reduce(UInt32(0)) { value, part in
            guard let b = UInt8(part) else { throw ToolIssue("IPv4 分段需要在 0 到 255 之间") }
            return (value << 8) | UInt32(b)
        }
    }

    private func dotted(_ n: UInt32) -> String {
        [24, 16, 8, 0].map { String((n >> $0) & 255) }.joined(separator: ".")
    }

    private func hardware(_ s: String) throws -> String {
        let clean = s.uppercased().filter { !":-. ".contains($0) }
        guard clean.allSatisfy(\.isHexDigit), clean.count <= 12 else { throw ToolIssue("请使用十六进制 MAC 地址") }
        return clean
    }

    func network() throws -> String {
        switch id {
        case "oui":
            let prefix = try hardware(trimmed)
            guard prefix.count >= 6 else { throw ToolIssue("需要至少 6 位前缀") }
            let vendors: [String: String] = try Self.resource("Vendors")
            let oui = String(prefix.prefix(6))
            return oui + "\n" + (vendors[oui] ?? "本地厂商库无对应信息")
        case "mac":
            let prefix = try hardware(self["固定前缀"])
            let sep = self["分隔符"] == "无" ? "" : self["分隔符"]
            return try repeated {
                let base =
                    prefix
                    + (0..<6).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined().dropFirst(
                        prefix.count)
                var digits = Array(base)
                if prefix.count < 2 { digits[1] = Array("26AE").randomElement()! }
                let value = stride(from: 0, to: 12, by: 2).map { String(digits[$0...$0 + 1]) }.joined(separator: sep)
                return self["格式"] == "大写" ? value : value.lowercased()
            }
        case "ula":
            guard let subnet = UInt16(self["子网 ID"], radix: 16) else { throw ToolIssue("子网 ID 应为四位十六进制数") }
            let global = UInt64.random(in: 0..<(1 << 40))
            let prefix = String(format: "fd%02llx:%04llx:%04llx", global >> 32, (global >> 16) & 65535, global & 65535)
            return "本地前缀  \(prefix)::/48\n子网  \(prefix):\(String(subnet,radix:16))::/64"
        case "range":
            let start = try address(self["起始地址"])
            let end = try address(self["结束地址"])
            guard start <= end else { throw ToolIssue("起始地址不能大于结束地址") }
            let size = UInt64(end) - UInt64(start) + 1
            var cursor = UInt64(start)
            var blocks = [String]()
            while cursor <= end {
                let power = min(cursor.trailingZeroBitCount, 63 - (UInt64(end) - cursor + 1).leadingZeroBitCount)
                blocks.append(dotted(UInt32(cursor)) + "/\(32-power)")
                cursor += UInt64(1) << power
            }
            let list = size > 65536 ? "范围过大，仅显示等价 CIDR" : (start...end).map(dotted).joined(separator: "\n")
            return "\(size) 个地址\n\(blocks.joined(separator:", "))\n\n\(list)"
        case "ipv4":
            let n = try address(trimmed)
            return
                "IPv4  \(dotted(n))\n十进制  \(n)\n十六进制  0x\(String(n,radix:16).leftPadded(8))\n二进制  0b\(String(n,radix:2).leftPadded(32))\n八进制  \(String(n,radix:8))\nIPv6  ::ffff:\(dotted(n))"
        default:
            let p = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            guard p.count == 2, let length = Int(p[1]), (0...32).contains(length) else {
                throw ToolIssue("请输入 CIDR，例如 10.0.0.1/24")
            }
            let n = try address(String(p[0]))
            let mask = UInt32.max << (32 - length)
            let first = n & mask
            let last = first | ~mask
            let offset: UInt32 = length < 31 ? 1 : 0
            let total = UInt64(last) - UInt64(first) + 1
            return
                "网络  \(dotted(first))/\(length)\n掩码  \(dotted(mask))\n反掩码  \(dotted(~mask))\n广播  \(length < 31 ? dotted(last):"无")\n可用范围  \(dotted(first+offset)) – \(dotted(last-offset))\n地址数  \(total)\n可用数  \(total-UInt64(offset)*2)"
        }
    }
}
