# LaTeX-LanguageKit

A Swift package for incremental parsing and delimiter recovery in a subset of LaTeX. The library product is `LaTeXLanguage`. It supports macOS 13 and iOS 16 or later.

Keep a `LaTeXParser` for each document. Its first parse returns a source-ordered tree and recovery events. On subsequent edits, pass the new source, the replaced UTF-16 range in the previous source, and the replacement's UTF-16 length. Recovered closing nodes occupy zero source units.

```swift
import LaTeXLanguage

var parser = try LaTeXParser()
let source = #"\textbf{Draft"#
let initial = parser.parse(source)
let end = source.utf16.count
let repaired = parser.parse(source + "}", edit: end..<end, replacementLength: 1)
```

`LaTeXLabelIndex` resolves literal labels and references within one document. Update it after parsing, using the same source and parser. A client can request a definition at a UTF-16 offset and present diagnostics for unresolved references and duplicate names.

Run `swift test` to exercise recovery, checkpoint reuse, incremental equivalence and label binding. The lexer restarts at a line boundary so completing an environment command can reclassify earlier tokens on the same line. ModEdit owns rendering, the section outline and navigation UI.
