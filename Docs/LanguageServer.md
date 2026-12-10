# LaTeX project language server

`latex-language-server` is an optional command-line product of this package.
It serves one proven workflow over LSP: edit LaTeX/BibTeX, see recovery and binding
diagnostics, and navigate includes, labels, references and citations across files.
It does not depend on ModEdit or require a separate parser implementation.

## Build and exercise

From the LaTeX-LanguageKit checkout, with Swift 6.1 on macOS:

```sh
swift build --product latex-language-server
swift test
python3 Scripts/lsp-smoke.py .build/debug/latex-language-server
```

Configure an LSP client to launch the **absolute path** of
`.build/debug/latex-language-server` with argument `--stdio`. The executable's
normal stdout is exclusively Content-Length-framed JSON-RPC; startup errors go
to stderr. `--help` prints command-line usage instead of starting a session.
For a deployment build, use `swift build -c release --product latex-language-server`.

The Python smoke client keeps stdin open while waiting for responses, fragments
initialization bytes, uses non-ASCII JSON, edits source with UTF-16 ranges, fixes
an unclosed group, follows a citation into an unsaved bibliography, closes that
buffer to restore disk bindings, clears diagnostics and shuts down. It also
checks malformed framing and exit without shutdown. No third-party client is
needed for this reproducible transport test.

## Project root and open buffers

For a book or multi-file document, initialize with:

```json
{"initializationOptions":{"rootDocument":"file:///absolute/path/to/main.tex"}}
```

This is an explicit entry document, not a workspace directory. It can remain
closed in the editor. Its include/bibliography closure supplies the context
for opened chapters and bibliography buffers. The `rootUri` / `workspaceFolders`
values do not identify which TeX file is the entry document, so the server does
not guess by recursively searching the workspace or executing TeX commands.

Without an explicit root, open TeX documents are candidate roots. A containing
root takes precedence over an opened chapter; otherwise the largest containing
closure wins, with a deterministic path tie-break. For overlapping books, use
one server per book and supply `rootDocument` to remove that ambiguity.

Open text always overrides disk text, including `.bib` buffers. Closing a buffer
restores its disk version when it remains part of the project. Diagnostics for
files leaving the active closure are cleared. Client URI spellings are retained
even when canonical paths differ (for example `/tmp` versus `/private/tmp`).
LaTeXProjectSession owns all include, label and citation policies and its existing
100-file / 8-MiB source limits. The server does not duplicate those bindings.

Changes, open/close, save, definition requests and client-supplied
`workspace/didChangeWatchedFiles` notifications refresh the project. The server
currently does not install file-system watchers or dynamically register client
watchers. A definition request always sees current disk sources. The first
version intentionally avoids a background workspace index.

## Neovim example

Using Neovim's built-in LSP client, add a project-specific configuration like:

```lua
local project = "/absolute/path/to/book"
local server = "/absolute/path/to/LaTeX-LanguageKit/.build/debug/latex-language-server"
vim.api.nvim_create_autocmd("FileType", {
  pattern = { "tex", "plaintex", "bib" },
  callback = function()
    vim.lsp.start({
      name = "latex-project-trial",
      cmd = { server, "--stdio" },
      root_dir = project,
      init_options = { rootDocument = vim.uri_from_fname(project .. "/main.tex") },
    })
  end,
})
```

Use this configuration for the selected book, not globally for unrelated TeX
projects. All of its buffers must attach to the same client for unsaved overlays
to be shared. `vim.lsp.buf.definition()` navigates the key under the caret;
Neovim displays pushed diagnostics through its normal diagnostic UI. This example
uses the documented [vim.lsp.start](https://neovim.io/doc/user/lsp/#vim.lsp.start())
interface; it has not been manually exercised in an interactive Neovim session.
A VS Code client can launch the same executable via a language-client extension;
no VS Code extension is bundled here.

## Supported protocol surface

The server implements the corresponding subset of
[LSP 3.17](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/):

- `initialize`, `initialized`, `shutdown`, `exit`.
- Open/close synchronization, incremental `didChange` (also accepting full-text
  replacement), and save notifications.
- `textDocument/publishDiagnostics`, with versions for open documents.
- `textDocument/definition` for include/resource paths, labels and citation keys.
- `workspace/didChangeWatchedFiles` as a client-triggered refresh.

Positions use UTF-16; content lengths count UTF-8 bytes. Ranged changes are
applied in order to the preceding change's result, then committed atomically.
Versions must increase. Invalid ranges, negative positions, boolean versions,
and surrogate-splitting edits are rejected without changing the buffer. Invalid
notifications produce a log message rather than an illegal JSON-RPC response;
a client can resynchronize using a newer full-text change. Unknown requests get
method-not-found responses. Malformed JSON gets a parse-error response; malformed
framing closes the transport because its next boundary cannot be trusted.
Bodies are limited to 8 MiB and headers to 8 KiB.

The driver orders ordinary messages so diagnostics cannot overtake a later
edit, while cancellation notifications reach the active request independently.
The library's `process` entry point also expects a serial caller, one per client.
LaTeX syntax parsing retains safe checkpoints across edits and unchanged project
facts are reused. Forming the current text/difference and publishing diagnostics
still visits source data; this is not a rope or a claim of sublinear end-to-end
scheduling. Changed BibTeX files use the kit's existing full parse.

Formatting, pull diagnostics, semantic-token range/delta, transports other than
stdio and workspace-wide discovery are not advertised. Recovery,
reference and rename policies are language-owned, while framing, stdio and
versioned recovery-action encoding are shared through LanguageToolingLSP.

## Shared wire transport

The existing `LaTeXLanguageServer.LSPFrameDecoder` name is preserved as a public
alias of `LanguageToolingLSP.LSPFrameDecoder`. The executable now uses the same
stdio driver as the Markdown server, including byte-based lengths, fragmented
reads and stderr-only transport failures. LaTeX project analysis, root/include
handling and citation behavior remain owned by this package.

## Recovery actions, references and rename

The server offers `textDocument/codeAction` quick fixes for parser insertions:
missing braces, math delimiters and environment closers. LaTeXRecoveryTooling
supplies exactly the diagnostics/repairs used by ModEdit. Literal code actions
and `workspace.workspaceEdit.documentChanges` must both be supported by the
client. Returned edits carry its current document version.

`textDocument/references` honors `includeDeclaration` for literal label/ref and
citation bindings. `textDocument/prepareRename` and `textDocument/rename` use
LaTeXProjectSession.Analysis, including queries on bibliography entry keys.
Labels and citation keys are separate namespaces. Multi-citation commands edit
only the selected key. Verbatim examples, comments and literal URL/path bodies
are excluded by the CST-derived command analysis.

Rename requires versioned document changes. Open files carry their client version;
closed files use LSP's null version after refreshing disk content. The client
applies the workspace edit; the server never writes files. All affected known
open project contexts must agree about the declaration. Duplicate keys, a target
name already declared, capture of an unresolved reference, incomplete constructs
and missing include/bibliography files reject the operation without partial edits.

The supported closure is the loaded literal include/bibliography graph, not a
recursive workspace search or a TeX expansion engine. Key names must contain only
letters, digits or _:.-. Macro-generated keys/includes and BibTeX crossref/xdata
bindings are outside this trial. Only the supported `\label`/`\ref` and citation
command family participates; this does not introduce additional reference macros.

In the Neovim callback above, add `vim.lsp.buf.references`, `vim.lsp.buf.rename`
and `vim.lsp.buf.code_action` mappings as desired. The smoke test applies a brace
repair and a citation rename to two unsaved buffers and verifies bindings afterward.

## Completion, hover, semantic tokens and cancellation

Control-word completion replaces the whole word including its backslash. Literal
`\ref{...}` and citation-key completion use the current include/bibliography
closure, including unsaved bibliography buffers. The supported first profile
covers simple required key groups (and comma-separated citation keys); optional
citation notes, macro-generated keys and arbitrary TeX expansion are not claimed.
Comments and verbatim examples do not offer completions. Hover describes known
control words or resolved label/citation bindings with their declaration file.

Full-document semantic tokens color CST control words, delimiters, comments and
protected examples, plus project-owned label/citation keys. Bibliography buffers
currently expose entry-key declarations rather than a complete BibTeX theme.
All positions are UTF-16. Full results carry the current open-buffer version in
their result ID; delta/range requests and completion resolution/snippets are not
advertised. The production parser and its recovery policy are unchanged.

`LanguageServerStdio` receives cancellation separately from ordered document work.
Queued queries can be skipped; active tasks are cancelled cooperatively and
return one -32800 response. Unknown/completed IDs are ignored. Synchronous parsing
and project analysis are not forcibly preempted: the scheduler waits for them to
unwind before processing another edit. No text-sync notification is cancelled.

## Dependency-aware update mode

The default rechecks closed dependencies during project refreshes, keeping
clients without a complete watcher feed correct. To enable selective disk reads
and skip unrelated roots, initialize with:

```json
{"initializationOptions":{"rootDocument":"file:///book/main.tex","fileChangeNotifications":true}}
```

Enable this only when the host delivers a complete
`workspace/didChangeWatchedFiles` feed for the project, including missing-file
creation, deletion and literal include aliases. The option does not register a
watcher on the client's behalf. Open-buffer changes are detected separately;
closing an overlay restores disk contents. Explicit definition/reference/rename
refreshes retain a conservative rescan fallback. A failed or cancelled refresh
forces a rescan before reuse, preserving invalidations from the failed batch.

Unchanged diagnostic payloads are suppressed. Open-document version changes and
files leaving the closure still publish their updated/cleared state. Clients
retain the last diagnostic publication, as required for pushed diagnostics.
`lastProjectUpdates` exposes work sets for analyzed roots without adding a wire
method or a debug pane. See the [62-file work campaign](ProjectUpdates.md).
