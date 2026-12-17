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

Run `swift test` to exercise recovery, checkpoint reuse, incremental equivalence and label binding. The lexer restarts at a line boundary so completing an environment command can reclassify earlier tokens on the same line. ModEdit owns rendering, the section outline and navigation UI. See [parser output materialization](Docs/ParserMaterialization.md) for allocation policy and shared text ownership.

## Project labels and includes

Retain a `LaTeXProjectSession` and call `analyze(root:source:overlays:load:)`
with the root's current text, canonical file URLs for unsaved buffers, and a
host file loader. The returned analysis contains diagnostics by file and
definition locations from the same set of sources. By default each update reloads closed include contents. A complete `changedFiles`
batch enables selective disk reads, while unchanged facts and indexed bindings
are retained. See [dependency-aware updates and the work campaign](Docs/ProjectUpdates.md). Hosts should check
that source revisions are still current before publishing a result.

The project follows literal braced `\input` and `\include` arguments.
Paths are relative to the containing file and default to the `.tex` extension.
It diagnoses missing includes, include cycles, duplicate labels and unresolved
or ambiguous references. Comments and verbatim examples do not add bindings.
The project is limited to 100 distinct files and 8 MiB of decoded source.


## LL grammar recovery experiment

Run the optional experiment from this checkout:

```sh
swift test -c release
swift run -c release latex-grammar-experiment /tmp/latex-grammar-trial
```

It compiles a compact LaTeX grammar through Grammar and LL-Parsing, compares
recovery with the `LaTeXLanguage.LaTeXParser` compiled from this checkout, and exports a
validated `LanguageExperimentBundle` plus quality observations. The LL
dependency belongs to the experiment executable.

The production parser remains `LaTeXParser`. See the current
[adoption decision](Experiments/LaTeXCore/AdoptionDecision.md) for the measured
release decision and remaining gates. Earlier [experiment reports](Experiments/LaTeXCore/README.md)
are historical evidence, not the current adoption verdict.

To repeat the adoption campaign, use a new output directory:

```sh
python3 Scripts/latex-adoption.py --output /tmp/latex-adoption-new
python3 Scripts/test_latex_adoption.py
```

The runner builds the optimized executable, verifies repeated quality/work
results and independent fresh parses, and records source and dependency hashes.
A valid report exits successfully even when its decision is `retain-reference`.
Add `--window-log /path/to/window.log` to include the production editor benchmark
described in the adoption report. Parser timings alone cannot qualify a new
engine for the editor.

## Bibliographies and citations

`LaTeXProjectSession` also loads literal `\bibliography{one,two}` and
`\addbibresource[options]{file.bib}` resources relative to their containing TeX
file. `.bib` is the default extension. BibTeX-LanguageKit owns bibliography
syntax, entry key extraction and repairs; the project owns bindings between
citation uses and entry declarations. Both include and bibliography sources
share the file/byte limits. Unsaved overlays take precedence over disk contents.

Supported uses are `\cite`, `\citep`, `\citet`, `\autocite`, `\textcite`,
`\parencite` and `\nocite`, including a star, optional notes and comma-separated
keys. Each key has its own UTF-16 range. `\nocite{*}` does not create a missing-key
warning. Labels and citation keys occupy independent namespaces. Analysis
reports missing resources, unresolved or ambiguous citations, and duplicate keys;
`definition(in:at:)` navigates resource paths and individual citation keys.

Unchanged bibliography analyses are reused; changed bibliographies currently
receive a full grammar/lexical pass. Macro expansion, bibliography style
processing, remote resources and dynamic file names are deliberately outside
this literal source workflow. A host should retain the root project context
when asking about documents included by another root.

## Language server

Build the optional `latex-language-server` executable to use the shared LaTeX
project workflow from an LSP client. It supports UTF-16 document synchronization,
recovery/binding diagnostics and cross-file definition navigation for includes,
labels and citations. The library product remains independent of the server.
See [setup, capabilities, root selection and the stdio smoke test](Docs/LanguageServer.md).

## Optional HTML and math conversion

`LaTeXRendering` is an optional product, separate from parser and LSP targets.
It provides an embeddable HTML body and static MathML using bundled KaTeX 0.19.1.
Its private bounded cache stores successful and failed formulas. The unchanged
KaTeX runtime and license live in this product's resource bundle; there is no
network fetch or browser JavaScript requirement.

```swift
import LaTeXLanguage
import LaTeXRendering

let body = LaTeXHTML.render(source) // One-off parsing and conversion.
// When a consumer already owns incremental syntax:
let reusedBody = LaTeXHTML.render(source, syntax: syntax)
let formulas = LaTeXMath.formulas(syntax.nodes[...], source: source as NSString)
```

Use the source snapshot that produced `syntax`. Formula ranges are UTF-16 source
coordinates and `nodes` retains the original indices of the supplied slice.
Consumers own their HTML page shell, security policy, preview scheduling and
export UI. This is a common-command preview, not a full TeX typesetting engine.
Unfinished delimiters use parser-owned recovery; untypesettable equations fall
back to escaped literal MathML text.

macOS app packagers must copy `LaTeX-LanguageKit_LaTeXRendering.bundle` alongside
other SwiftPM resource bundles into the app's resources. It contains both the
KaTeX script and its license. SwiftPM executables and iOS consumers use the same
bundle. Parser-only clients do not link JavaScriptCore or rendering resources.

The rendering product is a local candidate for 0.4.8 until published. Run
`swift test` for conversion, recovery, source-coordinate, incremental/fresh,
cache eviction and parser/LSP/experiment regression coverage.
