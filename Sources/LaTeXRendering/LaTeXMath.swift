import Foundation
import JavaScriptCore
import LaTeXLanguage

/// KaTeX runs in a private JavaScriptCore VM. WebKit and exported files
/// receive static MathML, including the TeX annotation for accessibility.
public enum LaTeXMath {
    // Static initialization publishes the VM once. Every subsequent cache/JS
    // access is serialized by the lock; JSValue never escapes this owner.
    private final class Engine: @unchecked Sendable {
        let lock = NSLock()
        /// Results by formula. Typing in prose re-renders every formula of
        /// the document; only a changed one needs KaTeX again.
        var cache = FormulaCache(capacity: 512)
        let render: JSValue?
        init() {
            let context = JSContext()
            // SwiftPM command-line clients use Bundle.module. A macOS app may
            // copy this package's bundle into Contents/Resources instead; resolve
            // that location first, without referring to any particular editor.
            let packaged = Bundle.main.resourceURL?.appendingPathComponent("LaTeX-LanguageKit_LaTeXRendering.bundle")
            let bundle = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
            if let url = bundle.url(forResource: "katex-0.19.1.min", withExtension: "js", subdirectory: "KaTeX"),
               let script = try? String(contentsOf: url, encoding: .utf8) {
                context?.evaluateScript(script)
            }
            render = context?.evaluateScript("""
                (function(tex, display) {
                  try { return katex.renderToString(tex, {output:'mathml', displayMode:display,
                    throwOnError:true, trust:false, maxExpand:250, maxSize:20}); }
                  catch (_) { return null; }
                })
                """)
        }
        func html(_ tex: String, display: Bool) -> String? {
            lock.lock()
            defer { lock.unlock() }
            let key = FormulaCache.Key(tex: tex, display: display)
            if let hit = cache.value(for: key) { return hit }
            guard tex.utf16.count <= 32768, let result = render?.call(withArguments: [tex, display]),
                  result.isString else {
                // Failures are cached too: the same bad input would run the
                // same expensive KaTeX failure again on every refresh.
                cache.insert(nil, for: key)
                return nil
            }
            let html = result.toString()
            cache.insert(html, for: key)
            return html
        }
    }
    private static let engine = Engine()

    /// Source and node coordinates stay with the caller's syntax. In particular,
    /// slices retain their original node indices rather than being renumbered.
    public struct Formula {
        public let range: Range<Int>
        public let html: String
        public let nodes: ClosedRange<Int>
    }

    public static func formulas(_ nodes: ArraySlice<LaTeXNode>, source: NSString) -> [Formula] {
        var start: LaTeXNode?
        var openingIndex = 0
        var depth = 0
        var missing = ""
        var result: [Formula] = []
        for index in nodes.indices {
            let node = nodes[index]
            if let opening = start {
                switch node.kind {
                case .open: depth += 1
                case .close where depth > 0:
                    depth -= 1
                    // Synthetic closing nodes have no source spelling. Supply
                    // their recovered braces to KaTeX, not to the document.
                    if node.range.isEmpty, case .close(let name) = node.kind,
                       ["group","frac","denominator","textbf","texttt","emph","textit"].contains(name) { missing += "}" }
                case .close:
                    let body = opening.range.upperBound..<node.range.lowerBound
                    let raw = source.substring(with: NSRange(body))
                    let display: Bool
                    if case .open("math display") = opening.kind { display = true } else { display = false }
                    let html = engine.html(raw + missing, display: display)
                        ?? "<math><mtext>" + HTMLText.escape(raw) + "</mtext></math>"
                    result.append(.init(range: opening.range.lowerBound..<node.range.upperBound, html: html, nodes: openingIndex...index))
                    start = nil
                default: break
                }
            } else if case .open(let name) = node.kind, name == "math" || name == "math display" {
                openingIndex = index
                start = node
                depth = 0
                missing = ""
            }
        }
        return result
    }

}
