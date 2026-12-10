import Foundation
import Darwin
import LaTeXLanguageServer

@main
struct Runner {
    static func main() async {
        if CommandLine.arguments.dropFirst().contains("--help") {
            print("latex-language-server [--stdio]\nLSP diagnostics, recovery actions, definitions, references, rename, completion, hover and semantic tokens for LaTeX/BibTeX projects. See Docs/LanguageServer.md.")
            return
        }
        guard CommandLine.arguments.dropFirst().allSatisfy({ $0 == "--stdio" }) else {
            FileHandle.standardError.write(Data("Usage: latex-language-server [--stdio]\n".utf8))
            exit(2)
        }
        let server = LaTeXLanguageServer()
        exit(await LanguageServerStdio.run(process: { await server.process($0) },
                                          terminationStatus: { await server.terminationStatus }))
    }
}
