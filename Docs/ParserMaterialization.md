# Parser output materialization

LaTeXParser reuses its checkpoint prefix and parses the remaining token suffix.
It now reserves one output array before copying that prefix and appending new
nodes, with headroom for small edits. The estimate uses the retained prefix plus
the current suffix, so replacing a large document with a short one does not
reserve the old document's node capacity.

Lexer 0.12.3 captures native UTF-8 token text once. Retained tokens and the retained
CST prefix carry that decoded value into later parses and projections. LaTeX adds
no text cache or editor-specific state. Node kinds, exact display spelling,
UTF-16 source ranges, recovery actions and restart/checkpoint policy are unchanged.
The API still returns a flat node array, so prefix copying remains linear work.

Run `swift test` for the incremental/fresh differential campaign, recovery and
project/LSP suites. The large-document clearing test guards against retaining a
large output slab for an empty source. ModEdit's ProjectionBenchmarkTests measures
parsing, document construction and the complete presentation separately; its
LaTeXEditingBenchmarkTests also covers early and late edits.
