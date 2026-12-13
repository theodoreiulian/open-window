import Foundation

/// A single key-value entry in a Valve KeyValues (VDF/ACF) object.
public struct VDFEntry: Sendable, Equatable {
    public let key: String
    public let value: VDFValue

    public init(key: String, value: VDFValue) {
        self.key = key
        self.value = value
    }
}

/// An ordered collection of VDF key-value entries supporting case-insensitive lookup.
public struct VDFObject: Sendable, Equatable {
    public let entries: [VDFEntry]

    public init(entries: [VDFEntry] = []) {
        self.entries = entries
    }

    /// Returns the first value matching `key` case-insensitively.
    public func value(forKey key: String) -> VDFValue? {
        entries.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    /// Returns the string value for `key` (case-insensitive) if the matching entry is a string.
    public func string(forKey key: String) -> String? {
        guard case .string(let string) = value(forKey: key) else {
            return nil
        }
        return string
    }

    /// Returns the `Int` representation of the string value for `key` (case-insensitive).
    public func int(forKey key: String) -> Int? {
        guard let raw = string(forKey: key) else {
            return nil
        }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Returns the `UInt64` representation of the string value for `key` (case-insensitive).
    public func uint64(forKey key: String) -> UInt64? {
        guard let raw = string(forKey: key) else {
            return nil
        }
        return UInt64(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Returns the nested object for `key` (case-insensitive) if the matching entry is an object.
    public func object(forKey key: String) -> VDFObject? {
        guard case .object(let object) = value(forKey: key) else {
            return nil
        }
        return object
    }

    /// Returns all values matching `key` case-insensitively, preserving entry order.
    public func allValues(forKey key: String) -> [VDFValue] {
        entries.compactMap { entry in
            entry.key.caseInsensitiveCompare(key) == .orderedSame ? entry.value : nil
        }
    }
}

/// A value stored inside a VDF object: either a scalar string or a nested object.
public enum VDFValue: Sendable, Equatable {
    case string(String)
    case object(VDFObject)
}

/// Parser for Valve KeyValues text formats (`.vdf`, `.acf`).
public struct VDFParser: Sendable {
    private enum TokenKind: Equatable {
        case string(String)
        case openBrace
        case closeBrace
    }

    private struct Token {
        let kind: TokenKind
        let line: Int
    }

    /// Parses Valve VDF/ACF text into a root `VDFObject`.
    public static func parse(_ text: String) throws -> VDFObject {
        let tokens = try tokenize(text)
        var cursor = 0
        return try parseObject(tokens: tokens, cursor: &cursor, openBraceLine: nil)
    }

    /// Reads and parses a Valve VDF/ACF file at `url` into a root `VDFObject`.
    public static func parse(fileAt url: URL) throws -> VDFObject {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw OpenWindowError.ioError(
                operation: "read",
                path: url.path,
                underlying: error.localizedDescription
            )
        }

        guard let text = decodeText(data) else {
            throw OpenWindowError.vdfParseError(
                line: 1,
                message: "Unable to decode VDF file as UTF-8: \(url.lastPathComponent)"
            )
        }
        return try parse(text)
    }

    // MARK: - Decoding

    private static func decodeText(_ data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                return String(data: data, encoding: .utf16)
            }
        }
        return nil
    }

    // MARK: - Lexer

    private static func tokenize(_ text: String) throws -> [Token] {
        let scalars = Array(text.unicodeScalars)
        var index = 0
        var line = 1

        // Strip UTF-8 BOM if present.
        if index < scalars.count, scalars[index].value == 0xFEFF {
            index += 1
        }

        var tokens: [Token] = []

        while index < scalars.count {
            let scalar = scalars[index]

            if scalar == "\r" {
                line += 1
                index += 1
                if index < scalars.count, scalars[index] == "\n" {
                    index += 1
                }
                continue
            }

            if scalar == "\n" {
                line += 1
                index += 1
                continue
            }

            if scalar == " " || scalar == "\t" || scalar == "\u{000B}" || scalar == "\u{000C}" {
                index += 1
                continue
            }

            // Single-line comment `// ...`
            if scalar == "/", index + 1 < scalars.count, scalars[index + 1] == "/" {
                index += 2
                while index < scalars.count, scalars[index] != "\n", scalars[index] != "\r" {
                    index += 1
                }
                continue
            }

            if scalar == "{" {
                tokens.append(Token(kind: .openBrace, line: line))
                index += 1
                continue
            }

            if scalar == "}" {
                tokens.append(Token(kind: .closeBrace, line: line))
                index += 1
                continue
            }

            if scalar == "\"" {
                let startLine = line
                let value = try readQuotedString(scalars: scalars, index: &index, line: &line, startLine: startLine)
                tokens.append(Token(kind: .string(value), line: startLine))
                continue
            }

            let tokenLine = line
            let value = readUnquotedToken(scalars: scalars, index: &index)
            tokens.append(Token(kind: .string(value), line: tokenLine))
        }

        return tokens
    }

    private static func readQuotedString(
        scalars: [UnicodeScalar],
        index: inout Int,
        line: inout Int,
        startLine: Int
    ) throws -> String {
        // Consume opening quote.
        index += 1
        var output = String.UnicodeScalarView()

        while index < scalars.count {
            let scalar = scalars[index]

            if scalar == "\"" {
                index += 1
                return String(output)
            }

            if scalar == "\\" {
                index += 1
                guard index < scalars.count else {
                    throw OpenWindowError.vdfParseError(
                        line: startLine,
                        message: "Unterminated quoted string at escape sequence"
                    )
                }
                let escaped = scalars[index]
                index += 1
                switch escaped {
                case "\"":
                    output.append("\"")
                case "\\":
                    output.append("\\")
                case "n":
                    output.append("\n")
                case "t":
                    output.append("\t")
                case "r":
                    output.append("\r")
                default:
                    // Preserve unrecognized escapes (e.g. unescaped Windows backslashes) verbatim.
                    output.append("\\")
                    output.append(escaped)
                }
                continue
            }

            if scalar == "\r" {
                line += 1
                output.append(scalar)
                index += 1
                if index < scalars.count, scalars[index] == "\n" {
                    output.append("\n")
                    index += 1
                }
                continue
            }

            if scalar == "\n" {
                line += 1
            }

            output.append(scalar)
            index += 1
        }

        throw OpenWindowError.vdfParseError(
            line: startLine,
            message: "Unterminated quoted string"
        )
    }

    private static func readUnquotedToken(
        scalars: [UnicodeScalar],
        index: inout Int
    ) -> String {
        var output = String.UnicodeScalarView()

        while index < scalars.count {
            let scalar = scalars[index]

            if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
                || scalar == "\u{000B}" || scalar == "\u{000C}"
                || scalar == "{" || scalar == "}" || scalar == "\""
            {
                break
            }

            if scalar == "/", index + 1 < scalars.count, scalars[index + 1] == "/" {
                break
            }

            output.append(scalar)
            index += 1
        }

        return String(output)
    }

    // MARK: - Recursive-descent parser

    private static func parseObject(
        tokens: [Token],
        cursor: inout Int,
        openBraceLine: Int?
    ) throws -> VDFObject {
        var entries: [VDFEntry] = []

        while cursor < tokens.count {
            let token = tokens[cursor]

            switch token.kind {
            case .closeBrace:
                guard openBraceLine != nil else {
                    throw OpenWindowError.vdfParseError(
                        line: token.line,
                        message: "Unexpected closing '}'"
                    )
                }
                cursor += 1
                return VDFObject(entries: entries)

            case .openBrace:
                throw OpenWindowError.vdfParseError(
                    line: token.line,
                    message: "Expected key before '{'"
                )

            case .string(let key):
                cursor += 1
                guard cursor < tokens.count else {
                    throw OpenWindowError.vdfParseError(
                        line: token.line,
                        message: "Expected value for key '\(key)', found end of input"
                    )
                }

                let valueToken = tokens[cursor]
                switch valueToken.kind {
                case .string(let stringValue):
                    cursor += 1
                    entries.append(VDFEntry(key: key, value: .string(stringValue)))

                case .openBrace:
                    cursor += 1
                    let nested = try parseObject(
                        tokens: tokens,
                        cursor: &cursor,
                        openBraceLine: valueToken.line
                    )
                    entries.append(VDFEntry(key: key, value: .object(nested)))

                case .closeBrace:
                    throw OpenWindowError.vdfParseError(
                        line: valueToken.line,
                        message: "Expected value for key '\(key)', found '}'"
                    )
                }
            }
        }

        if let openBraceLine {
            throw OpenWindowError.vdfParseError(
                line: openBraceLine,
                message: "Unexpected end of input: missing closing '}'"
            )
        }

        return VDFObject(entries: entries)
    }
}
