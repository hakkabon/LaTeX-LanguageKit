import Foundation

// Literal command facts are produced solely from the production CST.
extension LaTeXProjectSession {
    static func commands(in source: String) throws -> [Command] {
        try commandFacts(in: source).commands
    }

    static func commandFacts(in source: String) throws -> (commands: [Command], syntaxComplete: Bool) {
        var parser = try LaTeXParser()
        let syntax = parser.parse(source)
        let nodes = syntax.nodes
        let text = source as NSString
        var literal: String?
        var commands: [Command] = []
        var literalEnd = 0
        for i in nodes.indices {
            let node = nodes[i]
            if node.range.lowerBound < literalEnd { continue }
            switch node.kind {
            case .open(let name) where name == "env:verbatim" || name == "env:verbatim*":
                literal = name
            case .close(let name) where name == literal:
                literal = nil
            case .text where literal == nil:
                if ["\\url", "\\path"].contains(node.display) {
                    var j = i + 1
                    while j < nodes.count, case .text = nodes[j].kind,
                          nodes[j].display.allSatisfy(\.isWhitespace) { j += 1 }
                    if j < nodes.count, case .open("group") = nodes[j].kind {
                        // URL/path contents have literal catcodes. Use balanced
                        // CST boundaries, not a regex that stops at nested braces.
                        var depth = 0
                        while j < nodes.count {
                            switch nodes[j].kind {
                            case .open: depth += 1
                            case .close: depth -= 1
                            default: break
                            }
                            if depth == 0 { literalEnd = nodes[j].range.upperBound; break }
                            j += 1
                        }
                    }
                    continue
                }
                let citation = citationCommands.contains(node.display)
                let bibliography = bibliographyCommands.contains(node.display)
                guard citation || bibliography || ["\\input", "\\include", "\\label", "\\ref"].contains(node.display) else { continue }
                var j = i + 1
                while j < nodes.count, case .text = nodes[j].kind,
                      nodes[j].display.allSatisfy(\.isWhitespace) { j += 1 }
                // Optional notes and resource options remain CST text. Skip them
                // only before the required, balanced key group.
                if citation || bibliography {
                    var brackets = 0
                    var valid = true
                    while j < nodes.count {
                        if case .open("group") = nodes[j].kind, brackets == 0 { break }
                        if case .text = nodes[j].kind {
                            for character in nodes[j].display {
                                if character == "[" { brackets += 1 }
                                else if character == "]", brackets > 0 { brackets -= 1 }
                                else if brackets == 0, !character.isWhitespace, character != "*" { valid = false }
                            }
                        } else if brackets == 0 { valid = false }
                        if !valid { break }
                        j += 1
                    }
                    guard valid, brackets == 0 else { continue }
                }
                guard j < nodes.count, case .open("group") = nodes[j].kind else { continue }
                let start = nodes[j].range.upperBound
                j += 1
                while j < nodes.count, case .text = nodes[j].kind { j += 1 }
                guard j < nodes.count, case .close("group") = nodes[j].kind,
                      !nodes[j].range.isEmpty else { continue }
                let range = start..<nodes[j].range.lowerBound
                let value = text.substring(with: NSRange(range))
                if citation || node.display == "\\bibliography" {
                    // Preserve each key's UTF-16 range for multi-citation navigation.
                    var cursor = range.lowerBound
                    for component in value.components(separatedBy: ",") {
                        let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
                        let componentText = component as NSString
                        if !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace || "\\%#".contains($0) }) {
                            let local = componentText.range(of: trimmed)
                            let start = cursor + local.location
                            commands.append(.init(name: node.display, value: trimmed, range: start..<(start + local.length)))
                        }
                        cursor += componentText.length + 1
                    }
                } else {
                    guard !value.isEmpty, !value.contains(where: { $0.isWhitespace || "\\%#".contains($0) }) else { continue }
                    commands.append(.init(name: node.display, value: value, range: range))
                }
            default: break
            }
        }
        return (commands, syntax.recovery.events.isEmpty)
    }

}
