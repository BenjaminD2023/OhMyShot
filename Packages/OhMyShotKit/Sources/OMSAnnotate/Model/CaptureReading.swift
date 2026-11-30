/// What reading a capture's text gives the tools that use it, made by the app, which reads text, for one
/// picture: the redaction tool's suggestions and the lines the highlighter snaps to, in the picture's
/// pixels with a top-left origin. Each is read the first time it is asked for, and what both need of the
/// picture is read once, for whichever asks first. Each throws when the picture could not be read; asked
/// again, it reads again.
nonisolated public struct RedactionScanResult: Sendable, Equatable {
    public var suggestions: [RedactionSuggestion]
    public var isPartial: Bool

    public init(suggestions: [RedactionSuggestion], isPartial: Bool = false) {
        self.suggestions = suggestions
        self.isPartial = isPartial
    }
}

nonisolated public struct CaptureReading: Sendable {
    /// What reading finds better covered.
    public var redactionSuggestions: @Sendable () async throws -> [RedactionSuggestion]
    /// Optional coverage-aware scan that reports partial results when one pass times out.
    public var redactionScan: (@Sendable () async throws -> RedactionScanResult)?
    /// Where the lines of text lie, and the words in them.
    public var textLines: @Sendable () async throws -> [TextLine]

    public init(
        redactionSuggestions: @escaping @Sendable () async throws -> [RedactionSuggestion] = { [] },
        redactionScan: (@Sendable () async throws -> RedactionScanResult)? = nil,
        textLines: @escaping @Sendable () async throws -> [TextLine] = { [] }
    ) {
        self.redactionSuggestions = redactionSuggestions
        self.redactionScan = redactionScan
        self.textLines = textLines
    }

    public func scanRedactions() async throws -> RedactionScanResult {
        if let redactionScan {
            return try await redactionScan()
        }
        return RedactionScanResult(suggestions: try await redactionSuggestions(), isPartial: false)
    }
}
