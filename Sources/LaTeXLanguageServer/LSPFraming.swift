// Preserve the existing public import while sharing the tested wire codec
// and stdio driver with other language servers.
@_exported import LanguageToolingLSP

public typealias LSPFrameDecoder = LanguageToolingLSP.LSPFrameDecoder
