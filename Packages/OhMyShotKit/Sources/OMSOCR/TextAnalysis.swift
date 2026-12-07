import CoreGraphics
import Foundation
import Vision

/// A QR code or barcode found in an image.
public struct OCRCode: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case qr, aztec, dataMatrix, pdf417, ean13, ean8, upce, code128, code39, other

        /// A two-dimensional code rather than a row of bars.
        public var isMatrix: Bool {
            switch self {
            case .qr, .aztec, .dataMatrix, .pdf417: true
            default: false
            }
        }
    }

    public var payload: String
    public var kind: Kind
    /// In image pixels, top-left origin.
    public var box: CGRect
}

/// Everything the OCR panel shows about an image: its text read by L1, tables, and codes.
public struct TextAnalysis: Sendable {
    public var result: OCRResult
    /// Structure from Vision's document request, cells filled from the L1 lines where they fit.
    public var tables: [OCRTable]
    public var codes: [OCRCode]
}

extension VisionPipeline {
    /// Reads the text with L1, then finds codes alongside the document request for tables.
    /// The document request waits for L1 and uses the same process-wide recognition slot. It runs
    /// on every image: a table whose columns sit close reads as one line per row, so the lines alone
    /// cannot rule a table out, and skipping it saved only about 80 ms and 15 MB.
    ///
    /// The lines are read in pieces when the image is large (`recognize`). Tables and codes are not: a table
    /// or a code taller than a piece's overlap would be cut in two, and the whole image's request finds the
    /// 281-cell table 7000 pixels tall that its pieces' requests split (Docs/ocr.md › Large pictures); the
    /// cells take their text from the pieces' lines all the same.
    @concurrent
    public func analyze(_ image: CGImage) async throws -> TextAnalysis {
        let deadline = ContinuousClock.now + options.overallTimeout
        let result = try await recognize(image)
        return try await Self.analyze(
            result, until: deadline,
            tables: { try await documentTables(in: image) }, codes: { try await detectCodes(in: image) }
        )
    }

    /// Optional readings share the image's deadline, but keep their outcomes independently: a stalled
    /// table request must not discard a code already read, or the other way round.
    static func analyze(
        _ result: OCRResult, until deadline: ContinuousClock.Instant,
        tables: @escaping @Sendable () async throws -> [OCRTable],
        codes: @escaping @Sendable () async throws -> [OCRCode]
    ) async throws -> TextAnalysis {
        try Task.checkCancellation()
        guard deadline > .now else { return TextAnalysis(result: result, tables: [], codes: []) }
        async let tableReading = withTimeout(deadline - .now) {
            try await tables().map { $0.filled(from: result.lines) }
        }
        async let codeReading = withTimeout(deadline - .now, codes)
        let foundTables = (try? await tableReading) ?? []
        let foundCodes = (try? await codeReading) ?? []
        try Task.checkCancellation()
        return TextAnalysis(result: result, tables: foundTables, codes: foundCodes)
    }

    func detectCodes(in image: CGImage) async throws -> [OCRCode] {
        try await Self.codes(in: image, request: DetectBarcodesRequest(), timeout: options.timeout)
    }

    /// The kinds of code looked for over a selection: QR codes and the barcodes screenshots show (shop and
    /// product pages, tickets, labels). The rarer kinds wait for the OCR panel, which looks for every kind.
    static let selectionSymbologies: [BarcodeSymbology] = [
        .qr, .microQR, .ean13, .ean8, .upce, .code128, .code39, .code39Checksum, .code39FullASCII, .code39FullASCIIChecksum,
        .itf14, .i2of5, .i2of5Checksum,
    ]

    /// The codes in a selection, for the chips over it: one pass over the whole picture, as it is. Measured on
    /// a text page with a QR code (Docs/perf.md): about 15 ms at 800 × 600, 17 ms at 1920 × 1080, 30 ms at
    /// 3840 × 2160, and under 60 ms for a whole 6K display, and a selection drawn tight around a code, its
    /// quiet zone cut off, still reads. So the picture is neither shrunk, nor widened, nor read in two passes
    /// (QR codes first) as a slower decoder would want.
    /// The first native request can take several seconds to initialize even when warm requests take milliseconds.
    @concurrent
    public static func selectionCodes(in image: CGImage, timeout: Duration = .seconds(10)) async throws -> [OCRCode] {
        var request = DetectBarcodesRequest()
        request.symbologies = selectionSymbologies
        return try await codes(in: image, request: request, timeout: timeout)
    }

    private static func codes(in image: CGImage, request: DetectBarcodesRequest, timeout: Duration) async throws -> [OCRCode] {
        let size = CGSize(width: image.width, height: image.height)
        let observations = try await withTimeout(timeout) { try await request.perform(on: image) }
        return observations.compactMap { observation in
            guard let payload = observation.payloadString, !payload.isEmpty else { return nil }
            return OCRCode(
                payload: payload,
                kind: Self.kind(of: observation.symbology),
                box: observation.boundingBox.toImageCoordinates(size, origin: .upperLeft)
            )
        }
    }

    func documentTables(in image: CGImage) async throws -> [OCRTable] {
        guard #available(macOS 26, *) else { return [] }
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = options.primaryLanguages
        request.textRecognitionOptions.useLanguageCorrection = false
        request.barcodeDetectionOptions.enabled = false
        let configured = request
        let timeout = options.timeout
        let observations = try await withTimeout(timeout) {
            try await slots.run { try await configured.perform(on: image) }
        }
        let size = CGSize(width: image.width, height: image.height)
        return observations.first?.document.tables.map { table in
            OCRTable(
                rows: table.rows.map { row in row.map(\.content.text.transcript) },
                cellBoxes: table.rows.map { row in row.map { Self.pixelBox(of: $0.content.boundingRegion, in: size) } }
            )
        } ?? []
    }

    /// A region's bounding box in pixels with a top-left origin (Vision's is normalized, bottom-left).
    @available(macOS 26, *)
    private static func pixelBox(of region: NormalizedRegion, in size: CGSize) -> CGRect {
        let box = region.normalizedPath.boundingBoxOfPath
        return CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width, height: box.height * size.height)
    }

    private static func kind(of symbology: BarcodeSymbology) -> OCRCode.Kind {
        switch symbology {
        case .qr, .microQR: .qr
        case .aztec: .aztec
        case .dataMatrix: .dataMatrix
        case .pdf417, .microPDF417: .pdf417
        case .ean13: .ean13
        case .ean8: .ean8
        case .upce: .upce
        case .code128: .code128
        case .code39, .code39Checksum, .code39FullASCII, .code39FullASCIIChecksum: .code39
        default: .other
        }
    }
}
