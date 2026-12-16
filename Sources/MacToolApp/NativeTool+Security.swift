import CVaporBcrypt
import CommonCrypto
import CryptoKit
import Foundation
import Security

import class CryptoSwift.Rabbit
import class CryptoSwift.SHA3

extension NativeTool {
    private static func randomBytes(_ count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    private func digest(_ bytes: Data, _ algorithm: String, key: Data? = nil) -> Data {
        if let key {
            let block = algorithm.hasSuffix("-512") ? 72 : (["SHA384", "SHA512"].contains(algorithm) ? 128 : 64)
            let k = key.count > block ? digest(key, algorithm) : key
            let padded = k + Data(count: block - k.count)
            let inner = digest(Data(padded.map { $0 ^ 0x36 }) + bytes, algorithm)
            return digest(Data(padded.map { $0 ^ 0x5c }) + inner, algorithm)
        }
        switch algorithm {
        case "MD5": return Data(Insecure.MD5.hash(data: bytes))
        case "SHA1": return Data(Insecure.SHA1.hash(data: bytes))
        case "SHA224":
            var output = [UInt8](repeating: 0, count: 28)
            _ = bytes.withUnsafeBytes { CC_SHA224($0.baseAddress, CC_LONG(bytes.count), &output) }
            return Data(output)
        case "SHA384": return Data(SHA384.hash(data: bytes))
        case "SHA512": return Data(SHA512.hash(data: bytes))
        case "RIPEMD160": return RIPEMD160.hash(bytes)
        case "Keccak-512": return Data(SHA3(variant: .keccak512).calculate(for: Array(bytes)))
        case "SHA3-512": return Data(SHA3(variant: .sha512).calculate(for: Array(bytes)))
        default: return Data(SHA256.hash(data: bytes))
        }
    }

    func security() throws -> String {
        switch id {
        case "random-token":
            let lower = "abcdefghijklmnopqrstuvwxyz"
            let upper = lower.uppercased()
            let digits = "0123456789"
            let letters = lower + upper + digits
            let chars = Array(
                [
                    "包含符号": letters + "!@#$%^&*()-_=+[]{}|;:,.<>?/", "数字": digits, "小写": lower, "大写": upper,
                    "自定义": self["自定义字符"],
                ][self["字符集"]] ?? letters)
            let size = try number("长度", 1...4096)
            guard !chars.isEmpty, chars.allSatisfy({ $0.utf8.count <= 32 }) else { throw ToolIssue("请检查字符集") }
            return try repeated { String((0..<size).map { _ in chars.randomElement()! }) }
        case "digest", "hmac":
            let bytes = Data(input.utf8)
            let key = id == "hmac" ? Data(self["密钥"].utf8) : nil
            return ["SHA256", "SHA384", "SHA512", "SHA3-512", "Keccak-512", "RIPEMD160", "SHA224", "SHA1", "MD5"].map {
                name in
                let d = digest(bytes, name, key: key)
                let value =
                    self["输出"] == "Hex" ? d.toolHex : self["输出"] == "Binary" ? d.toolBits : d.base64EncodedString()
                return name + "\n" + value
            }.joined(separator: "\n\n")
        case "bcrypt":
            let pass = self["密码"]
            guard !pass.utf8.contains(0), pass.utf8.count <= 72 else { throw ToolIssue("密码最多 72 字节，不能包含空字符") }
            var salt = trimmed
            if action == 0 {
                let cost = try number("成本", 4...14)
                var chars = [CChar](repeating: 0, count: 32)
                _ = vapor_encode_base64(&chars, Array(Self.randomBytes(16)), 16)
                salt =
                    "$2b$" + String(cost).leftPadded(2) + "$"
                    + String(decoding: chars.prefix(22).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            } else if salt.range(of: #"^\$2[ab]\$(0[4-9]|1[0-4])\$[./A-Za-z0-9]{53}$"#, options: .regularExpression)
                == nil
            {
                throw ToolIssue("支持成本为 04 至 14 的 2a、2b 哈希")
            }
            var hash = [CChar](repeating: 0, count: 61)
            guard vapor_bcrypt_hashpass(pass, salt, &hash, 61) == 0 else { throw ToolIssue("哈希计算失败") }
            let result = String(decoding: hash.prefix(60).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return action == 0
                ? result : zip(result.utf8, salt.utf8).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 ? "匹配" : "不匹配"
        case "uuid", "ulid": return try repeated { try identifier() }
        case "cipher": return try cipher()
        case "mnemonic": return try mnemonic()
        case "otp": return try otp(at: Date())
        case "pdf": return try signedPDF()
        case "rsa":
            let size = try number("密钥位数", 2048...4096)
            let settings: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: size]
            guard let key = SecKeyCreateRandomKey(settings as CFDictionary, nil), let pub = SecKeyCopyPublicKey(key)
            else { throw ToolIssue("无法生成密钥") }
            func pem(_ key: SecKey, _ kind: String) throws -> String {
                guard let data = SecKeyCopyExternalRepresentation(key, nil) as Data? else { throw ToolIssue("无法导出密钥") }
                return "-----BEGIN RSA \(kind) KEY-----\n"
                    + data.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
                    + "\n-----END RSA \(kind) KEY-----"
            }
            return try pem(pub, "PUBLIC") + "\n\n" + pem(key, "PRIVATE")
        default:
            let value = self["密码"]
            guard let attempts = Double(self["每秒尝试次数"]), attempts.isFinite, attempts > 0, !value.isEmpty else {
                throw ToolIssue()
            }
            let alphabet = [("[a-z]", 26), ("[A-Z]", 26), ("[0-9]", 10), ("[^a-zA-Z0-9]", 33)].reduce(0) {
                $0 + (value.range(of: $1.0, options: .regularExpression) == nil ? 0 : $1.1)
            }
            let entropy = Double(value.count) * log2(Double(alphabet))
            return
                "长度  \(value.count)\n字符集  \(alphabet)\n理论熵  \(String(format:"%.2f",entropy)) bits\n平均尝试时间约 10^\(String(format:"%.2f",entropy*log10(2) - log10(attempts) - log10(2))) 秒"
        }
    }

    private func identifier() throws -> String {
        let now = Date().timeIntervalSince1970
        func big(_ n: UInt64) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
        var bytes = Self.randomBytes(16)
        let version = Int(self["版本"].dropFirst()) ?? 0
        if id == "ulid" || version == 7 {
            bytes.replaceSubrange(0..<6, with: big(UInt64(now * 1000)).suffix(6))
            if id == "ulid" {
                let s = Array("00" + bytes.toolBits)
                let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
                let value = String(
                    stride(from: 0, to: s.count, by: 5).map { alphabet[Int(String(s[$0..<$0 + 5]), radix: 2)!] })
                return self["格式"] == "小写" ? value.lowercased() : value
            }
        } else if version == 1 {
            let t = big(UInt64(now * 10_000_000) + 122_192_928_000_000_000)
            bytes.replaceSubrange(0..<8, with: t[4..<8] + t[2..<4] + t[0..<2])
            bytes[10] |= 1
        } else if version == 3 || version == 5 {
            guard let uuid = UUID(uuidString: self["命名空间"]) else { throw ToolIssue("命名空间应为 UUID") }
            let source = withUnsafeBytes(of: uuid.uuid) { Data($0) } + Data(self["v3 / v5 名称"].utf8)
            bytes = Data(digest(source, version == 3 ? "MD5" : "SHA1").prefix(16))
        }
        bytes[6] = (bytes[6] & 15) | UInt8(version << 4)
        bytes[8] = (bytes[8] & 63) | 128
        if version == 0 { bytes = Data(count: 16) }
        let value = [0..<4, 4..<6, 6..<8, 8..<10, 10..<16].map { Data(bytes[$0]).toolHex }.joined(
            separator: self["格式"] == "紧凑" ? "" : "-")
        return self["格式"] == "大写" ? value.uppercased() : value
    }

    private func mnemonic() throws -> String {
        let words = try String(contentsOf: DeveloperTool.directory.appendingPathComponent("BIP39.txt"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count == 2048 else { throw ToolIssue("词库损坏") }
        let entropy: Data
        var check = ""
        if action == 2 {
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            guard [12, 15, 18, 21, 24].contains(parts.count) else { throw ToolIssue("请检查单词数") }
            let bits = try parts.map { part in
                guard let i = words.firstIndex(of: String(part)) else { throw ToolIssue("包含词库以外的单词") }
                return String(i, radix: 2).leftPadded(11)
            }.joined()
            check = String(bits.suffix(parts.count / 3))
            entropy = try Self.bitData(String(bits.dropLast(check.count)))
        } else {
            entropy = try action == 1 ? Data(toolHex: trimmed) : Self.randomBytes(number("单词数", 12...24) / 3 * 4)
        }
        guard [16, 20, 24, 28, 32].contains(entropy.count) else { throw ToolIssue("熵长度应为 128、160、192、224 或 256 位") }
        let checksum = String(digest(entropy, "SHA256").toolBits.prefix(entropy.count / 4))
        if action == 2 {
            guard check == checksum else { throw ToolIssue("助记词校验和不匹配") }
            return entropy.toolHex
        }
        let bits = Array(entropy.toolBits + checksum)
        return stride(from: 0, to: bits.count, by: 11).map { words[Int(String(bits[$0..<$0 + 11]), radix: 2)!] }.joined(
            separator: " ")
    }

    func otp(at date: Date) throws -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        if action == 2 { return String((0..<32).map { _ in alphabet.randomElement()! }) }
        let value = self["Base32 密钥"].uppercased().filter { !$0.isWhitespace && $0 != "=" }
        let bits = try value.map { c -> String in
            guard let i = alphabet.firstIndex(of: c) else { throw ToolIssue("请输入 Base32 密钥") }
            return String(i, radix: 2).leftPadded(5)
        }.joined()
        guard bits.count >= 8, bits.count % 8 < 5, !bits.suffix(bits.count % 8).contains("1") else {
            throw ToolIssue("Base32 长度或尾位无效")
        }
        let key = try Self.bitData(String(bits.dropLast(bits.count % 8)))
        let step = try number("周期（秒）", 1...3600)
        let len = try number("位数", 6...8)
        let seconds = Int(date.timeIntervalSince1970)
        let msg = withUnsafeBytes(of: UInt64(seconds / step).bigEndian) { Data($0) }
        let mac = digest(msg, self["摘要"], key: key)
        let offset = Int(mac.last! & 15)
        let n = mac[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fff_ffff
        let code = String(String(n).leftPadded(len).suffix(len))
        if action == 1 { return code == self["待验证码"] ? "匹配" : "不匹配" }
        return code + "\n本周期剩余 \(step-seconds%step) 秒"
    }

    private func cipher() throws -> String {
        let password = self["密钥"]
        let name = self["算法"]
        guard !password.isEmpty else { throw ToolIssue("请填写密钥") }
        let encrypt = action == 0
        let source = try encrypt ? Data(input.utf8) : Data(toolBase64: trimmed)
        guard encrypt || source.count >= 16 else { throw ToolIssue("密文不完整") }
        let salt = encrypt ? Self.randomBytes(16) : Data(source.prefix(16))
        let content = encrypt ? source : Data(source.dropFirst(16))
        var derived = [UInt8](repeating: 0, count: 64)
        let status = password.withCString {
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), $0, password.utf8.count, Array(salt), 16,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &derived, 64)
        }
        guard status == kCCSuccess else { throw ToolIssue("密钥派生失败") }
        if name == "AES-GCM" {
            let key = SymmetricKey(data: Data(derived.prefix(32)))
            if encrypt {
                guard let sealed = try AES.GCM.seal(content, using: key).combined else { throw ToolIssue() }
                return (salt + sealed).base64EncodedString()
            }
            return try AES.GCM.open(AES.GCM.SealedBox(combined: content), using: key).decodedString()
        }
        let configs = [
            "AES": (kCCAlgorithmAES, 32, 16), "DES": (kCCAlgorithmDES, 8, 8), "TripleDES": (kCCAlgorithm3DES, 24, 8),
            "RC4": (kCCAlgorithmRC4, 16, 0), "Rabbit": (-1, 16, 8),
        ]
        guard let (algorithm, size, ivSize) = configs[name], encrypt || content.count >= ivSize + 32 else {
            throw ToolIssue()
        }
        let authKey = SymmetricKey(data: Data(derived.suffix(32)))
        if !encrypt {
            guard
                HMAC<SHA256>.isValidAuthenticationCode(
                    content.suffix(32), authenticating: Data(name.utf8) + source.dropLast(32), using: authKey)
            else {
                throw ToolIssue("算法、密钥或密文不匹配")
            }
        }
        let iv = encrypt ? Self.randomBytes(ivSize) : Data(content.prefix(ivSize))
        let message = encrypt ? content : Data(content.dropFirst(ivSize).dropLast(32))
        let key = Array(derived.prefix(size))
        let result: Data
        if name == "Rabbit" {
            result = try Data(Rabbit(key: key, iv: Array(iv)).encrypt(Array(message)[...]))
        } else {
            let capacity = message.count + 16
            var output = [UInt8](repeating: 0, count: capacity)
            var count = 0
            let code = CCCrypt(
                CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(algorithm),
                CCOptions(ivSize == 0 ? 0 : kCCOptionPKCS7Padding), key, key.count, Array(iv), Array(message),
                message.count, &output, capacity, &count)
            guard code == kCCSuccess else { throw ToolIssue("加解密失败") }
            result = Data(output.prefix(count))
        }
        if !encrypt { return try result.decodedString() }
        let envelope = salt + iv + result
        return (envelope + Data(HMAC<SHA256>.authenticationCode(for: Data(name.utf8) + envelope, using: authKey)))
            .base64EncodedString()
    }

    private func signedPDF() throws -> String {
        guard let file else { throw ToolIssue("请先选择 PDF 文件") }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.starts(with: Data("%PDF-".utf8)), data.count <= 64 * 1024 * 1024 else {
            throw ToolIssue("仅支持 64 MB 以内的 PDF")
        }
        let regex = try NSRegularExpression(pattern: #"/ByteRange\s*\[\s*0\s+(\d+)\s+(\d+)\s+(\d+)\s*\]"#)
        // One UTF-16 code unit per byte keeps offsets aligned with the original binary file.
        let text = String(decoding: data.map(UInt16.init), as: UTF16.self) as NSString
        let matches = regex.matches(in: text as String, range: NSRange(location: 0, length: text.length))
        guard !matches.isEmpty, matches.count <= 32 else { throw ToolIssue("未找到支持的分离式签名，或签名数量超过 32") }
        let reports = try matches.map { match -> String in
            let fields = (1...3).compactMap { Int(text.substring(with: match.range(at: $0))) }
            guard fields.count == 3, fields[0] > 0, fields[1] <= data.count, fields[1] - fields[0] > 2,
                fields[2] <= data.count - fields[1], data[fields[0]] == 60, data[fields[1] - 1] == 62,
                fields[1] - fields[0] < 2_000_000
            else { throw ToolIssue("签名字节范围异常") }
            let hex = String(decoding: data[fields[0] + 1..<fields[1] - 1], as: UTF8.self).filter { !$0.isWhitespace }
            let der = try Data(toolHex: hex)
            guard der.count > 4, der[0] == 0x30 else { throw ToolIssue("签名格式无效") }
            let n = der[1] < 128 ? 0 : Int(der[1] & 127)
            guard n <= 4, der.count >= n + 2 else { throw ToolIssue() }
            let length = n == 0 ? Int(der[1]) : der[2..<2 + n].reduce(0) { $0 * 256 + Int($1) }
            guard length <= der.count - 2 - n, der.dropFirst(2 + n + length).allSatisfy({ $0 == 0 }) else {
                throw ToolIssue()
            }
            let signed = data.prefix(fields[0]) + data[fields[1]..<fields[1] + fields[2]]
            var decoder: CMSDecoder?
            guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder,
                CMSDecoderSetDetachedContent(decoder, signed as CFData) == errSecSuccess,
                der.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, length + 2 + n) })
                    == errSecSuccess,
                CMSDecoderFinalizeMessage(decoder) == errSecSuccess
            else { throw ToolIssue("无法读取 CMS 签名") }
            var status = CMSSignerStatus(rawValue: 0)!
            var certificate: SecCertificate?
            guard
                CMSDecoderCopySignerStatus(decoder, 0, SecPolicyCreateBasicX509(), false, &status, nil, nil)
                    == errSecSuccess,
                status == .valid, CMSDecoderCopySignerCert(decoder, 0, &certificate) == errSecSuccess, let certificate
            else {
                return "签名无法验证"
            }
            let signer = SecCertificateCopySubjectSummary(certificate) as String? ?? "未知"
            let tail = data.count - fields[1] - fields[2]
            return "CMS 签名匹配  \(signer)\n签名范围之后有 \(tail) 字节"
        }
        return reports.joined(separator: "\n\n") + "\n仅检查声明的字节范围与首个签名者。未验证证书信任、吊销或 PDF 显示内容。"
    }
}
