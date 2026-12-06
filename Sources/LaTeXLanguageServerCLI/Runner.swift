import Foundation
import Darwin
import LaTeXLanguageServer

@main
struct Runner {
    static func main() async {
        if CommandLine.arguments.dropFirst().contains("--help") {
            print("latex-language-server [--stdio]\nLSP diagnostics and definitions for LaTeX/BibTeX projects. See Docs/LanguageServer.md.")
            return
        }
        guard CommandLine.arguments.dropFirst().allSatisfy({ $0 == "--stdio" }) else {
            FileHandle.standardError.write(Data("Usage: latex-language-server [--stdio]\n".utf8))
            exit(2)
        }
        let server = LaTeXLanguageServer()
        var decoder = LSPFrameDecoder()
        do {
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                // POSIX read returns available pipe bytes immediately. Buffered
                // FileHandle reads can wait for the whole chunk, deadlocking
                // an interactive client that is waiting for initialize's reply.
                let count = bytes.withUnsafeMutableBytes {
                    Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if count == 0 { break }
                decoder.append(Data(bytes.prefix(count)))
                while let body = try decoder.next() {
                    for response in await server.process(body) {
                        try FileHandle.standardOutput.write(contentsOf: LSPFrameDecoder.encode(response))
                    }
                    if let status = await server.terminationStatus { exit(status) }
                }
            }
            try decoder.finish()
        } catch {
            // stdout belongs exclusively to framed JSON-RPC traffic.
            FileHandle.standardError.write(Data("latex-language-server: \(error)\n".utf8))
            exit(1)
        }
    }
}
