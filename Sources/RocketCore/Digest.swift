import CryptoKit
import Foundation

extension Data {
    /// Stable lowercase identifiers for conversation links, notices and local files.
    package var sha256Hex: String {
        let digits = Array("0123456789abcdef".utf8)
        let digest = SHA256.hash(data: self)
        var result = [UInt8]()
        result.reserveCapacity(SHA256.Digest.byteCount * 2)
        for byte in digest {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }
}
