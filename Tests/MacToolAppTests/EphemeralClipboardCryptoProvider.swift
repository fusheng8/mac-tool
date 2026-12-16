import Foundation
import MacToolCore
@testable import MacToolApp

struct EphemeralClipboardCryptoProvider: ClipboardCryptoProviding {
    private let cipher: ClipboardCipher
    let statusDescription = "AES-256-GCM · 测试密钥"

    init(keyData: Data = Data(repeating: 0xA5, count: 32)) {
        cipher = ClipboardCipher(keyData: keyData)
    }

    func seal(_ data: Data) throws -> Data {
        try cipher.seal(data)
    }

    func open(_ data: Data) throws -> Data {
        try cipher.open(data)
    }

    func authenticationHash(_ data: Data) -> String {
        cipher.authenticationHash(data)
    }
}
