import Foundation

extension SourceSyntaxTokenizer.TokenBuilder {
    /// Appends a UTF-8 byte span from `bytes` as a token, preserving the
    /// source text exactly while avoiding per-character String allocations.
    @inline(__always)
    mutating func append(
        bytes: [UInt8],
        from start: Int,
        to end: Int,
        _ kind: SyntaxToken.Kind
    ) {
        guard end > start else { return }
        append(String(decoding: bytes[start..<end], as: UTF8.self), kind)
    }

    @inline(__always)
    mutating func append(_ byte: UInt8, _ kind: SyntaxToken.Kind) {
        append(String(decoding: [byte], as: UTF8.self), kind)
    }
}

/// Byte-level lexical predicates shared by the companion tokenizers.
enum TokenScan {
    @inline(__always)
    static func isDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    @inline(__always)
    static func isHexDigit(_ byte: UInt8) -> Bool {
        isDigit(byte)
            || (byte >= 0x41 && byte <= 0x46)
            || (byte >= 0x61 && byte <= 0x66)
    }

    @inline(__always)
    static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    @inline(__always)
    static func isIdentifierStart(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || byte == 0x5F || byte >= 0x80
    }

    @inline(__always)
    static func isIdentifierPart(_ byte: UInt8) -> Bool {
        isIdentifierStart(byte) || isDigit(byte)
    }

    @inline(__always)
    static func isXMLNamePart(_ byte: UInt8) -> Bool {
        isIdentifierPart(byte) || byte == 0x3A || byte == 0x2D || byte == 0x2E
    }

    @inline(__always)
    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0D
    }

    @inline(__always)
    static func isHorizontalWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09
    }

    static func word(in bytes: [UInt8], from start: Int, to end: Int) -> String {
        String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// Matches a PascalCase type-style identifier (uppercase start, at least
    /// one lowercase character and at least two characters total).
    static func isPascalCase(_ word: String) -> Bool {
        guard word.count >= 2 else { return false }
        let scalars = word.unicodeScalars
        guard let first = scalars.first, first.value >= 0x41, first.value <= 0x5A else {
            return false
        }
        return scalars.dropFirst().contains { $0.value >= 0x61 && $0.value <= 0x7A }
    }

    static func matches(
        _ bytes: [UInt8],
        at index: Int,
        end: Int,
        _ literal: StaticString,
        caseInsensitive: Bool = false
    ) -> Bool {
        let expected = literal.utf8CodeUnitCount
        guard index + expected <= end else { return false }
        return literal.withUTF8Buffer { buffer in
            for offset in 0..<expected {
                var actual = bytes[index + offset]
                var wanted = buffer[offset]
                if caseInsensitive {
                    if actual >= 0x41 && actual <= 0x5A { actual += 0x20 }
                    if wanted >= 0x41 && wanted <= 0x5A { wanted += 0x20 }
                }
                if actual != wanted { return false }
            }
            return true
        }
    }

    static func identifierEnd(_ bytes: [UInt8], from start: Int, end: Int) -> Int {
        var index = start + 1
        while index < end && isIdentifierPart(bytes[index]) {
            index += 1
        }
        return index
    }

    static func stringEnd(
        _ bytes: [UInt8],
        from start: Int,
        end: Int,
        quote: UInt8,
        escapes: Bool,
        doubledQuoteEscape: Bool = false
    ) -> (end: Int, closed: Bool) {
        var index = start + 1
        while index < end {
            let byte = bytes[index]
            if escapes && byte == 0x5C {
                index += min(2, end - index)
                continue
            }
            if byte == quote {
                if doubledQuoteEscape,
                   index + 1 < end,
                   bytes[index + 1] == quote {
                    index += 2
                    continue
                }
                return (index + 1, true)
            }
            index += 1
        }
        return (end, false)
    }
}
