// swift-tools-version: 6.1
import PackageDescription

let package = Package(name: "LaTeX-LanguageKit", platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "LaTeXLanguage", targets: ["LaTeXLanguage"]),
        .library(name: "LaTeXRendering", targets: ["LaTeXRendering"]),
        .executable(name: "latex-grammar-experiment", targets: ["LaTeXGrammarExperiment"]),
        .library(name: "LaTeXLanguageServer", targets: ["LaTeXLanguageServer"]),
        .executable(name: "latex-language-server", targets: ["LaTeXLanguageServerCLI"])],
    dependencies: [
        .package(url: "https://github.com/hakkabon/BibTeX-LanguageKit.git", .upToNextMinor(from: "0.1.0")),
        .package(url: "https://github.com/hakkabon/LL-Parsing.git", .upToNextMinor(from: "0.5.4")),
        .package(url: "https://github.com/hakkabon/Parser.git", .upToNextMinor(from: "0.12.1")),
        .package(url: "https://github.com/hakkabon/Grammar.git", .upToNextMinor(from: "0.9.1")),
        .package(url: "https://github.com/hakkabon/Lexer.git", .upToNextMinor(from: "0.12.3")),
        .package(url: "https://github.com/hakkabon/Incremental-Parsing.git", .upToNextMinor(from: "0.33.0")),
        .package(url: "https://github.com/hakkabon/Language-Tooling.git", .upToNextMinor(from: "0.10.7")),
    ], targets: [.target(name: "LaTeXLanguage", dependencies: [
        .product(name: "BibTeXLanguage", package: "BibTeX-LanguageKit"),
        .product(name: "LanguageTooling", package: "Language-Tooling"),
        .product(name: "Parser", package: "Parser"),
        .product(name: "Grammar", package: "Grammar"),
        .product(name: "Lexer", package: "Lexer"),
        .product(name: "IncrementalParsing", package: "Incremental-Parsing"),
    ]),
    // Rendering and its bundled KaTeX runtime are opt-in. Parser and LSP
    // consumers do not acquire a dependency on JavaScriptCore or preview code.
    .target(name: "LaTeXRendering", dependencies: ["LaTeXLanguage"],
        resources: [.copy("Resources/KaTeX")]),
    .testTarget(name: "LaTeXRenderingTests", dependencies: ["LaTeXRendering"]),
    .target(name: "LaTeXLanguageServer", dependencies: [
        .product(name: "LanguageToolingLSP", package: "Language-Tooling"),
        "LaTeXLanguage",
        .product(name: "BibTeXLanguage", package: "BibTeX-LanguageKit"),
        .product(name: "LanguageTooling", package: "Language-Tooling"),
        .product(name: "IncrementalParsing", package: "Incremental-Parsing"),
    ]),
    .executableTarget(name: "LaTeXLanguageServerCLI", dependencies: ["LaTeXLanguageServer"]),
    .testTarget(name: "LaTeXLanguageServerTests", dependencies: ["LaTeXLanguageServer"]),
    .executableTarget(name: "LaTeXGrammarExperiment", dependencies: [
        "LaTeXLanguage",
        .product(name: "Grammar", package: "Grammar"),
        .product(name: "Lexer", package: "Lexer"),
        .product(name: "Parser", package: "Parser"),
        .product(name: "LL-Parsing", package: "LL-Parsing"),
        .product(name: "LanguageExperimentProtocol", package: "Language-Tooling"),
    ], resources: [.process("Resources")]),
    .testTarget(name: "LaTeXGrammarExperimentTests", dependencies: ["LaTeXGrammarExperiment"]),
    .testTarget(name: "LaTeXLanguageTests", dependencies: ["LaTeXLanguage"])
])
