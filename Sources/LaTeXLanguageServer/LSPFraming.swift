import Foundation

/// LSP lengths count UTF-8 bytes, not Swift characters or UTF-16 source units.
/// Retain this decoder across reads: a read may contain a header fragment,
/// several messages, or only part of a multibyte character in a JSON body.
public struct LSPFrameDecoder: Sendable {
    public enum FramingError: Error { case invalidHeader, messageTooLarge, truncatedMessage }
    public static let maximumBodyLength = 8 * 1024 * 1024
    private var buffer = Data()
    public init() {}
    public mutating func append(_ bytes: Data) { buffer.append(bytes) }
    public mutating func next() throws -> Data? {
        guard let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > 8192 { throw FramingError.invalidHeader }
            return nil
        }
        guard boundary.lowerBound - buffer.startIndex <= 8192,
              let header = String(data: buffer[..<boundary.lowerBound], encoding: .ascii) else {
            throw FramingError.invalidHeader
        }
        var length: Int?
        for line in header.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw FramingError.invalidHeader }
            if parts[0].lowercased() == "content-length" {
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                guard length == nil, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let count = Int(value) else { throw FramingError.invalidHeader }
                guard count <= Self.maximumBodyLength else { throw FramingError.messageTooLarge }
                length = count
            }
        }
        guard let length else { throw FramingError.invalidHeader }
        guard buffer.endIndex - boundary.upperBound >= length else { return nil }
        let end = boundary.upperBound + length
        let body = Data(buffer[boundary.upperBound..<end])
        buffer = Data(buffer[end...])
        return body
    }
    public func finish() throws {
        guard buffer.isEmpty else { throw FramingError.truncatedMessage }
    }
    public static func encode(_ body: Data) -> Data {
        Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
    }
}
