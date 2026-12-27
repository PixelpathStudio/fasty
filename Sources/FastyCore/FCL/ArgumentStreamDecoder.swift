import Foundation

/// Extracts the decoded value of one string field from a JSON object that arrives in arbitrary
/// fragments, as `response.function_call_arguments.delta` events deliver it.
///
/// The `run` tool's arguments are `{"commands": "<script>"}`. This decoder emits the script's
/// characters as soon as they are unambiguous, decoding JSON escapes (including `\uXXXX` and
/// surrogate pairs) that may be split across fragments. It never emits part of an escape.
public struct ArgumentStreamDecoder: Sendable {
    public enum DecodeError: Error, Equatable, Sendable, CustomStringConvertible {
        case malformed(String)
        public var description: String {
            if case .malformed(let m) = self { return "malformed arguments: \(m)" }
            return "malformed arguments"
        }
    }

    private enum State: Sendable, Equatable {
        case start
        case seekingKey
        case inKey
        case afterKey
        case seekingValue
        case inValue
        case skipStart
        case skipString
        case skipNested
        case skipLiteral
        case afterValue
        case done
    }

    private let field: String
    private var state: State = .start
    private var keyBuffer = ""
    private var escapePending = false
    private var unicodeHex: String?
    private var highSurrogate: UInt16?
    private var nestedDepth = 0
    private var nestedInString = false
    private var nestedEscape = false

    /// True once the target field's closing quote has been seen.
    public private(set) var isComplete = false

    public init(field: String = "commands") {
        self.field = field
    }

    /// Feed a fragment; returns newly decoded characters of the target field's value.
    public mutating func feed(_ fragment: String) throws -> String {
        var out = ""
        for scalar in fragment.unicodeScalars {
            try step(Character(scalar), into: &out)
        }
        return out
    }

    private mutating func step(_ ch: Character, into out: inout String) throws {
        switch state {
        case .done:
            return

        case .start:
            if ch.isWhitespace { return }
            guard ch == "{" else { throw DecodeError.malformed("arguments must be a JSON object") }
            state = .seekingKey

        case .seekingKey:
            if ch.isWhitespace || ch == "," { return }
            if ch == "\"" { state = .inKey; keyBuffer = ""; return }
            if ch == "}" { state = .done; return }
            throw DecodeError.malformed("expected a key")

        case .inKey:
            if escapePending { keyBuffer.append(ch); escapePending = false; return }
            if ch == "\\" { escapePending = true; return }
            if ch == "\"" { state = .afterKey; return }
            keyBuffer.append(ch)

        case .afterKey:
            if ch.isWhitespace { return }
            guard ch == ":" else { throw DecodeError.malformed("expected ':' after key") }
            state = keyBuffer == field ? .seekingValue : .skipStart

        case .seekingValue:
            if ch.isWhitespace { return }
            guard ch == "\"" else { throw DecodeError.malformed("field '\(field)' must be a string") }
            state = .inValue

        case .inValue:
            try decodeValueChar(ch, into: &out)

        case .skipStart:
            if ch.isWhitespace { return }
            if ch == "\"" { state = .skipString; escapePending = false; return }
            if ch == "{" || ch == "[" { state = .skipNested; nestedDepth = 1; nestedInString = false; return }
            state = .skipLiteral

        case .skipString:
            if escapePending { escapePending = false; return }
            if ch == "\\" { escapePending = true; return }
            if ch == "\"" { state = .afterValue }

        case .skipNested:
            if nestedInString {
                if nestedEscape { nestedEscape = false; return }
                if ch == "\\" { nestedEscape = true; return }
                if ch == "\"" { nestedInString = false }
                return
            }
            if ch == "\"" { nestedInString = true; return }
            if ch == "{" || ch == "[" { nestedDepth += 1; return }
            if ch == "}" || ch == "]" {
                nestedDepth -= 1
                if nestedDepth == 0 { state = .afterValue }
            }

        case .skipLiteral:
            if ch == "," { state = .seekingKey; return }
            if ch == "}" { state = .done; return }

        case .afterValue:
            if ch.isWhitespace { return }
            if ch == "," { state = .seekingKey; return }
            if ch == "}" { state = .done; return }
            throw DecodeError.malformed("expected ',' or '}'")
        }
    }

    private mutating func decodeValueChar(_ ch: Character, into out: inout String) throws {
        if var hex = unicodeHex {
            guard ch.isHexDigit else { throw DecodeError.malformed("bad \\u escape") }
            hex.append(ch)
            if hex.count < 4 { unicodeHex = hex; return }
            unicodeHex = nil
            guard let code = UInt16(hex, radix: 16) else { throw DecodeError.malformed("bad \\u escape") }
            if (0xD800...0xDBFF).contains(code) {
                highSurrogate = code
                return
            }
            if (0xDC00...0xDFFF).contains(code), let high = highSurrogate {
                highSurrogate = nil
                let scalar = 0x10000 + ((UInt32(high) - 0xD800) << 10) + (UInt32(code) - 0xDC00)
                if let u = Unicode.Scalar(scalar) { out.unicodeScalars.append(u) }
                return
            }
            highSurrogate = nil
            if let u = Unicode.Scalar(UInt32(code)) { out.unicodeScalars.append(u) }
            return
        }
        if escapePending {
            escapePending = false
            switch ch {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "b": out.append("\u{08}")
            case "f": out.append("\u{0C}")
            case "\"": out.append("\"")
            case "\\": out.append("\\")
            case "/": out.append("/")
            case "u": unicodeHex = ""
            default: throw DecodeError.malformed("bad escape \\\(ch)")
            }
            return
        }
        if ch == "\\" { escapePending = true; return }
        if ch == "\"" {
            state = .afterValue
            isComplete = true
            return
        }
        out.append(ch)
    }
}
