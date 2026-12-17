import Foundation
import LaTeXLanguage

/// Converts parser-owned syntax into an embeddable HTML body. Page shells,
/// browser security, document scheduling and export dialogs belong to callers.
public enum LaTeXHTML {
    /// Renders with a fresh parser. For one-off renders (export, tests); the
    /// live preview can supply syntax from its retained incremental parser.
    public static func render(_ source: String) -> String {
        guard var parser = try? LaTeXParser() else { return HTMLText.escape(source) }
        return render(source, syntax: parser.parse(source))
    }

    /// Renders an already parsed document. Source and syntax must describe the
    /// same snapshot: node ranges are UTF-16 offsets into that source.
    public static func render(_ source: String, syntax: LaTeXSyntax) -> String {
        // A complete document has a preamble; a fragment does not. Select the
        // body using parser nodes rather than searching for TeX delimiters.
        var nodes = syntax.nodes[...]
        if let begin = nodes.firstIndex(where: { if case .open("env:document") = $0.kind { true } else { false } }) {
            nodes = nodes.suffix(from: begin + 1).prefix {
                if case .close("env:document") = $0.kind { false } else { true }
            }
        }
        var html = ""
        let equations = LaTeXMath.formulas(nodes, source: source as NSString)
        var equation = 0
        for index in nodes.indices {
            if equation < equations.count, equations[equation].nodes.contains(index) {
                let math = equations[equation]
                if index == math.nodes.lowerBound { html += math.html }
                if index == math.nodes.upperBound { equation += 1 }
                continue
            }
            let node = nodes[index]
            switch node.kind {
            case .text:
                if node.display == "\n", node.range.count == 2,
                   (source as NSString).substring(with: NSRange(node.range)) == "\\\\" { html += "<br>" }
                else { html += HTMLText.escape(node.display) }
            case .open(let name):
                html += tags(name).0 + node.display
            case .close(let name):
                html += tags(name).1
            }
        }
        return html.components(separatedBy: "\n\n").filter { !$0.isEmpty }.map {
            $0.hasPrefix("<h") ? $0 : "<p>" + $0 + "</p>"
        }.joined(separator: "\n")
    }

    private static func tags(_ name: String) -> (String, String) {
        switch name {
        case "textbf": ("<strong>", "</strong>")
        case "textit", "emph": ("<em>", "</em>")
        case "texttt": ("<code>", "</code>")
        case "section": ("\n\n<h2>", "</h2>\n\n")
        case "subsection": ("\n\n<h3>", "</h3>\n\n")
        case "subsubsection": ("\n\n<h4>", "</h4>\n\n")
        case "sup": ("<sup>", "</sup>")
        case "sub": ("<sub>", "</sub>")
        case "math", "math display": ("<span class=\"\(name)\">", "</span>")
        default: ("", "")
        }
    }
}
