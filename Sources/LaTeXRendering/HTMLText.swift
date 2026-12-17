import Foundation

/// Escaping for text that is inserted into HTML.
enum HTMLText {
    /// Escapes `& < > " '` so `text` is inert in element content *and* in
    /// quoted attribute values.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&":  out += "&amp;"
            case "<":  out += "&lt;"
            case ">":  out += "&gt;"
            case "\"": out += "&quot;"
            case "'":  out += "&#39;"
            default:   out.append(character)
            }
        }
        return out
    }
}

