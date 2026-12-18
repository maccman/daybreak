import Darwin
import Foundation

extension String {
    /// Collapse runs of whitespace without allocating a substring for every word.
    package var singleLine: String {
        // Keep Swift's grapheme and whitespace rules for non-ASCII messages.
        guard utf8.allSatisfy({ $0 < 128 }) else {
            return split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var line = [UInt8]()
        line.reserveCapacity(utf8.count)
        var pendingSpace = false
        for byte in utf8 {
            if byte == 32 || (9...13).contains(byte) {
                pendingSpace = !line.isEmpty
            } else {
                if pendingSpace { line.append(32) }
                line.append(byte)
                pendingSpace = false
            }
        }
        return String(decoding: line, as: UTF8.self)
    }
}

/// Match literal substrings in normalized UTF-8, including content after an embedded NUL.
struct FoldedText: Sendable {
    private let bytes: Data

    init(_ text: String) {
        var lower = text.lowercased()
        // Plain ASCII is already in canonical form. Unicode still uses Foundation's NFC.
        let ascii = lower.withUTF8 { buffer in
            buffer.allSatisfy { $0 < 128 } ? Data(buffer: buffer) : nil
        }
        bytes = ascii ?? Data(lower.precomposedStringWithCanonicalMapping.utf8)
    }

    func contains(_ term: Self) -> Bool {
        guard !term.bytes.isEmpty, term.bytes.count <= bytes.count else { return false }
        return bytes.withUnsafeBytes { buffer in
            term.bytes.withUnsafeBytes { part in
                guard let start = buffer.baseAddress, let needle = part.baseAddress else { return false }
                return memmem(start, buffer.count, needle, part.count) != nil
            }
        }
    }
}
