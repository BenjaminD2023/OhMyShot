import CoreGraphics
import CoreText
import Foundation
import Vision

/// L1 OCR: Apple Vision plus OhMyShot's own post-processing.
///
/// One Vision request runs one recognition model, picked by its first language (Chinese and Japanese
/// share one that also reads English; Korean has its own), and a model drops what it cannot read without
/// a word. So the pipeline reads the image with the primary model, finds text regions it left empty, and
/// reads only those again with the fallback models. See Docs/ocr.md for the measurements behind this.
public struct VisionPipeline: OCREngine {
    public struct Options: Sendable {
        /// The first pass: a Chinese or Japanese language, then English.
        public var primaryLanguages: [Locale.Language]
        /// Passes for regions the first one missed, each its own model, in order.
        public var fallbackLanguages: [[Locale.Language]]
        public var assembly: TextAssembler.Options
        /// Per Vision request.
        public var timeout: Duration
        /// The entire image, including queued requests, pieces and language/repair passes.
        public var overallTimeout: Duration
        /// Explicit recovery mode for a fresh isolated reader: use the older accurate model for
        /// language configurations it supports, retaining the current model for all others.
        public var prefersCompatibilityRecognition: Bool
        /// Told how long each step and each Vision request took, for the benchmark's `--trace`.
        public var trace: (@Sendable (String) -> Void)?
        /// Whether a photograph of a page (turned in the picture, or seen at an angle) is read again straightened
        /// (`Straightening`).
        public var straightens = true

        public init(
            primaryLanguages: [Locale.Language] = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")],
            fallbackLanguages: [[Locale.Language]] = [[Locale.Language(identifier: "en-US")]],
            assembly: TextAssembler.Options = .init(),
            timeout: Duration = .seconds(10),
            overallTimeout: Duration = .seconds(60),
            prefersCompatibilityRecognition: Bool = false
        ) {
            self.primaryLanguages = primaryLanguages
            self.fallbackLanguages = fallbackLanguages
            self.assembly = assembly
            self.timeout = timeout
            self.overallTimeout = overallTimeout
            self.prefersCompatibilityRecognition = prefersCompatibilityRecognition
        }
    }

    public let name: String
    public var options: Options
    let slots: RecognitionSlots

    public init(name: String = "l1", options: Options = .init()) {
        self.init(name: name, options: options, slots: .shared)
    }

    /// Tests can occupy a private queue without holding up unrelated native Vision requests.
    init(name: String = "l1", options: Options = .init(), slots: RecognitionSlots) {
        self.name = name
        self.options = options
        self.slots = slots
    }

    private static let english = [Locale.Language(identifier: "en-US")]

    /// Whether the primary pass uses Apple's CJK model (Chinese or Japanese), which benefits from a
    /// whole-page Latin companion pass for pure-English pages, code blocks, and English lines.
    var primaryIsCJK: Bool {
        options.primaryLanguages.first.map { $0.languageCode == .chinese || $0.languageCode == .japanese } ?? false
    }

    /// The characters that show a page holds Chinese or Japanese. Not those of a stroke or two, which the Chinese
    /// model makes of ASCII dashes, bars and letters ("-rw-r--r--" read as "ーIW-KーーKーー"): counted, they kept a
    /// terminal's listing from the Latin model.
    static func cjkCount(_ characters: [Character]) -> Int {
        characters.filter { Script.isCJK($0) && !strokes.contains($0) }.count
    }

    private static let strokes: Set<Character> = ["ー", "一", "丨", "エ", "工", "二", "十", "卜", "ト", "口", "ロ"]

    /// Runs off the caller's actor: besides Vision's requests, the pipeline scans pixels.
    ///
    /// A large image is read in overlapping pieces (`PictureText.pieces`), one after another, and the pieces'
    /// lines are put together in the whole image's coordinates: one Vision request over a large image shrinks
    /// it and loses small text (Docs/ocr.md › Large pictures, in bands).
    ///
    /// A photograph of a page, turned in the picture or seen at an angle, is read again put straight (`straightened`).
    @concurrent
    public func recognize(_ image: CGImage) async throws -> OCRResult {
        let started = ContinuousClock.now
        return try await withTimeout(options.overallTimeout) {
            let lines = try await readImage(image)
            if options.straightens, let straight = try await straightened(image, read: lines) {
                var result = assembled(straight.lines, started: started)
                result.straightening = straight.how
                return result
            }
            return assembled(lines, started: started)
        }
    }

    /// The lines of a photograph of a page read again on the picture put straight, in the picture's own pixels, or nil
    /// when it needs no straightening or reads no better for it. A page in view whole, seen at an angle, is squared up
    /// (`Straightening.squaring`); one turned in the picture, by its lines' angle (`PageSlant`), turned upright. Vision is
    /// asked for a page only when the first reading's lines run off level (`Straightening.mayBePhotographed`): never for
    /// a screenshot. The second reading stands when it holds nine in ten of the first's characters at least.
    private func straightened(_ image: CGImage, read lines: [OCRLine]) async throws -> (lines: [OCRLine], how: Straightening)? {
        let angle = PageSlant.angle(of: lines)
        var how: Straightening?
        if Straightening.mayBePhotographed(lines), let page = try await documentCorners(in: image),
           let corners = Straightening.squaring(page: page, lines: lines, width: image.width, height: image.height) {
            how = Straightening.squaring(image, page: corners)
        }
        if how == nil, let angle {
            how = Straightening.turning(width: image.width, height: image.height, by: angle)
        }
        guard let how, let picture = how.picture(from: image) else { return nil }
        options.trace?("straightened (\(how.kind.rawValue)): \(picture.width)×\(picture.height)")
        let read = try await readImage(picture)
        let before = lines.reduce(0) { $0 + $1.text.count }, after = read.reduce(0) { $0 + $1.text.count }
        guard after * 10 >= before * 9 else { return nil }
        return (read.map { how.original($0) }, how)
    }

    /// The corners of the document Vision finds in the picture, in its pixels, or nil.
    private func documentCorners(in image: CGImage) async throws -> OCRLine.Corners? {
        let request = DetectDocumentSegmentationRequest()
        let size = CGSize(width: image.width, height: image.height)
        guard let document = try await withTimeout(options.timeout, {
            try await slots.run { try await request.perform(on: image) }
        }) else { return nil }
        return OCRLine.Corners(
            topLeft: document.topLeft.toImageCoordinates(size, origin: .upperLeft),
            topRight: document.topRight.toImageCoordinates(size, origin: .upperLeft),
            bottomRight: document.bottomRight.toImageCoordinates(size, origin: .upperLeft),
            bottomLeft: document.bottomLeft.toImageCoordinates(size, origin: .upperLeft)
        )
    }

    /// The picture in the file at `url`: a tall PNG's pieces are read from the file a band at a time
    /// (`PictureText.Bands`), the picture never decoded whole; any other picture is decoded and read as above.
    @concurrent
    public func recognize(fileAt url: URL) async throws -> OCRResult {
        try await withTimeout(options.overallTimeout) { try await recognizeFile(at: url) }
    }

    /// Builds a `TextAnalysis` reusing already-recognized `lines` (skipping redundant Vision text OCR),
    /// while still detecting document tables and all QR/barcode symbologies in `image` for the Recognized Text panel.
    @concurrent
    public func analysis(reusing lines: [OCRLine], in image: CGImage) async throws -> TextAnalysis {
        let deadline = ContinuousClock.now + options.overallTimeout
        try Task.checkCancellation()
        let ordered = ReadingOrder.sorted(lines)
        let text = TextAssembler.assemble(ordered, options: options.assembly)
        let result = OCRResult(lines: ordered, text: text, duration: .zero)
        return try await Self.analyze(
            result, until: deadline,
            tables: { try await documentTables(in: image) },
            codes: { try await detectCodes(in: image) }
        )
    }

    private func recognizeFile(at url: URL) async throws -> OCRResult {
        let started = ContinuousClock.now
        if let bands = PictureText.Bands(fileAt: url) {
            do {
                let merged = try await readPieces(bands.pieces, size: CGSize(width: bands.width, height: bands.height)) { piece in
                    guard let band = bands.image(of: piece) else { throw PictureText.Bands.Ended() }
                    return band
                }
                // Bands run across the whole width: no line is cut across them (`joinedAcrossColumns`).
                return assembled(LineNumbers.removed(from: merged).lines, started: started)
            } catch is PictureText.Bands.Ended {
                // Decoded, the picture is read as far as ImageIO makes it out.
            }
        }
        return try await recognize(PictureText.image(at: url))
    }

    private func assembled(_ lines: [OCRLine], started: ContinuousClock.Instant) -> OCRResult {
        let assembling = ContinuousClock.now
        let ordered = ReadingOrder.sorted(lines)
        let text = TextAssembler.assemble(ordered, options: options.assembly)
        options.trace?("assembly: \(Self.milliseconds(ContinuousClock.now - assembling)) ms")
        return OCRResult(lines: ordered, text: text, duration: ContinuousClock.now - started)
    }

    /// The lines of an image, whole or in pieces, not yet in reading order.
    private func readImage(_ image: CGImage) async throws -> [OCRLine] {
        let size = CGSize(width: image.width, height: image.height)
        let pieces = PictureText.pieces(width: image.width, height: image.height)
        guard pieces.count > 1 else { return try await readPiece(image) }
        let merged = try await readPieces(pieces, size: size) { image.cropping(to: $0) }
        let joined = try await joinedAcrossColumns(merged, pieces: pieces, in: image)
        let completed = try await completedAtCuts(joined, pieces: pieces, in: image)
        // A gutter of line numbers is found only with two numbers or more in view: a piece with fewer left its own.
        return LineNumbers.removed(from: completed) { InkProfile(image: image, box: $0) }.lines
    }

    /// The lines of `pieces` of a picture of `size`, each read as a picture of its own (`part` gives it; none when it
    /// can't), put together in the picture's coordinates.
    private func readPieces(_ pieces: [CGRect], size: CGSize, part: (CGRect) throws -> CGImage?) async throws -> [OCRLine] {
        var readings: [[OCRLine]] = []
        for (number, piece) in pieces.enumerated() {
            try Task.checkCancellation()
            guard let part = try part(piece) else {
                readings.append([])
                continue
            }
            options.trace?("piece \(number + 1) of \(pieces.count): \(Int(piece.minX)),\(Int(piece.minY)) \(part.width)×\(part.height)")
            readings.append(try await readPiece(part).map { $0.moved(by: piece.origin) })
        }
        return PieceMerge.merged(readings, pieces: pieces, size: size)
    }

    /// A line that runs across a whole overlap of two columns is cut in both (`PieceMerge.crossings`); each
    /// such line is read again whole, many of them stacked in a strip (a few strips, when there are dozens, since
    /// Vision shrinks a tall strip as it does a tall picture), and replaces its pieces if it reads about as long as
    /// they do together.
    private func joinedAcrossColumns(_ lines: [OCRLine], pieces: [CGRect], in image: CGImage) async throws -> [OCRLine] {
        let groups = PieceMerge.crossings(in: lines, pieces: pieces)
        guard !groups.isEmpty else { return lines }
        let wholes = groups.map { group in group.dropFirst().reduce(lines[group[0]].box) { $0.union(lines[$1].box) } }
        let first = lines.count
        let crops = LineStrip.crops(
            for: Array(first..<(first + wholes.count)),
            of: lines + wholes.map { OCRLine(text: "", box: $0, confidence: 1) },
            in: CGSize(width: image.width, height: image.height)
        )
        let latin = primaryIsCJK && groups.allSatisfy { group in group.allSatisfy { !Script.containsCJK(lines[$0].text) } }
        let found = try await readStrips(of: crops, in: image, languages: latin ? Self.english : options.primaryLanguages)
        var replaced = Set<Int>()
        var whole: [OCRLine] = []
        for (row, group) in groups.enumerated() {
            let parts = group.map { lines[$0] }
            guard let read = found[row]?.sorted(by: { $0.box.minX < $1.box.minX }) else { continue }
            let text = read.map(\.text).joined(separator: " ")
            guard PieceMerge.isWhole(text, of: parts) else { continue }
            replaced.formUnion(group)
            whole.append(OCRLine(
                text: text, box: wholes[row], confidence: read.map(\.confidence).min() ?? parts[0].confidence,
                direction: parts[0].direction, wrapsToNextLine: parts.last?.wrapsToNextLine
            ))
        }
        options.trace?("  column cuts: \(replaced.count) pieces of \(whole.count) lines read whole, \(groups.count - whole.count) left cut")
        return lines.indices.filter { !replaced.contains($0) }.map { lines[$0] } + whole
    }

    /// A line a column cut went through that the column beyond the cut read no part of has no second piece to
    /// be joined to (`PieceMerge.loneCuts`). It is read again with the stretch of its row past the cut, and gives way
    /// to that reading when it is the line read on past the cut (`PieceMerge.completes`).
    private func completedAtCuts(_ lines: [OCRLine], pieces: [CGRect], in image: CGImage) async throws -> [OCRLine] {
        let cuts = PieceMerge.loneCuts(in: lines, pieces: pieces)
        guard !cuts.isEmpty else { return lines }
        let first = lines.count
        let crops = LineStrip.crops(
            for: Array(first..<(first + cuts.count)),
            of: lines + cuts.map { OCRLine(text: "", box: $0.stretch, confidence: 1) },
            in: CGSize(width: image.width, height: image.height)
        )
        let latin = primaryIsCJK && cuts.allSatisfy { !Script.containsCJK(lines[$0.line].text) }
        let found = try await readStrips(of: crops, in: image, languages: latin ? Self.english : options.primaryLanguages)
        var lines = lines
        var completed = 0
        for (row, cut) in cuts.enumerated() {
            guard let read = found[row]?.sorted(by: { $0.box.minX < $1.box.minX }), let start = read.first else { continue }
            let line = lines[cut.line]
            let text = read.map(\.text).joined(separator: " ")
            let box = read.dropFirst().reduce(start.box) { $0.union($1.box) }
            guard PieceMerge.completes(line, text: text, box: box, before: cut.before, after: cut.after) else { continue }
            lines[cut.line] = OCRLine(
                text: text, box: line.box.union(box), confidence: read.map(\.confidence).min() ?? line.confidence,
                direction: line.direction, wrapsToNextLine: line.wrapsToNextLine
            )
            completed += 1
        }
        options.trace?("  lone cuts: \(completed) of \(cuts.count) lines read on past the cut")
        return lines
    }

    /// What is read in each of `crops`, stacked in strips (a few, when the crops are many), in the picture's pixels.
    private func readStrips(of crops: [CGRect], in image: CGImage, languages: [Locale.Language]) async throws -> [Int: [OCRLine]] {
        var found = [Int: [OCRLine]]()
        for batch in LineStrip.batches(of: crops) {
            guard let strip = LineStrip(source: image, crops: Array(crops[batch])) else { continue }
            for var read in try await readLines(in: strip.image, languages: languages) {
                guard let row = strip.row(of: read.box) else { continue }
                read.box = strip.sourceBox(of: read.box, row: row)
                read.corners = nil
                found[batch.lowerBound + row, default: []].append(read)
            }
        }
        return found
    }

    /// The lines of an image read as one piece: both models, the gaps between them, and the repairs.
    private func readPiece(_ image: CGImage) async throws -> [OCRLine] {
        var mark = ContinuousClock.now
        func lap(_ step: String) {
            guard let trace = options.trace else { return }
            let now = ContinuousClock.now
            trace("\(step): \(Self.milliseconds(now - mark)) ms")
            mark = now
        }
        // Finish the primary model before starting other requests: simultaneous model initialization
        // can stall Vision. When the primary model is CJK, a whole-page Latin pass also serves pure
        // English pages and English lines inside CJK pages. When the user chose another script
        // (Korean, Russian, Arabic, European Latin, or English alone), keep that primary reading
        // intact instead of overwriting it with English.
        options.trace?("primary pass started")
        var lines = try await readLines(in: image, languages: options.primaryLanguages)
        var fallbacks = options.fallbackLanguages
        let latin: [OCRLine]
        let rectangles: [CGRect]
        if primaryIsCJK {
            async let latinPage = readLines(in: image, languages: Self.english)
            async let detected = textRectangles(in: image)
            latin = (try? await latinPage) ?? []
            rectangles = try await detected
        } else {
            latin = []
            rectangles = fallbacks.isEmpty ? [] : try await textRectangles(in: image)
        }
        lap("first pass")

        var readByLatinModel = false
        if primaryIsCJK {
            // Text that is all but free of CJK (a stray misread glyph aside) reads better with the Latin
            // model: English UI, code. It cannot be the first pass: next to CJK its text detection misses
            // whole lines.
            let all = lines.flatMap(\.text).filter { !$0.isWhitespace }
            let cjk = Self.cjkCount(all)
            options.trace?("  decision: \(cjk) CJK of \(all.count) characters; Latin page read \(characterCount(latin)) against \(characterCount(lines))")
            if !all.isEmpty, cjk <= 2, Double(cjk) < Double(all.count) * 0.05,
               characterCount(latin) >= characterCount(lines) * 4 / 5 {
                lines = latin
                readByLatinModel = true
                // The Latin model drops the odd Chinese word (a name, a file name); let the primary model have
                // the regions it leaves empty first.
                fallbacks.insert(options.primaryLanguages, at: 0)
            }
        }

        lines = try await fillGaps(
            in: image, lines: lines, rectangles: rectangles, fallbacks: fallbacks,
            page: latin, hasLatinPage: primaryIsCJK
        )
        lap("gaps")
        let gutter = LineNumbers.removed(from: lines) { InkProfile(image: image, box: $0) }
        lines = gutter.lines
        if primaryIsCJK {
            lines = try await rereadCodeWithLatinModel(in: image, lines: lines, rightOf: gutter.end)
            lap("code")
            if !readByLatinModel {
                lines = try await readLatinLines(lines, page: latin, in: image)
            }
            lap("latin lines")
        }
        lines = inferLoneBrackets(in: lines, image: image)
        lap("lone brackets")
        return lines
    }

    // MARK: Reading

    /// Lines in `region` (the whole image when nil), in image pixels with a top-left origin, with spaces
    /// restored where the image shows them.
    private func readLines(in image: CGImage, languages: [Locale.Language], region: CGRect? = nil) async throws -> [OCRLine] {
        try Task.checkCancellation()
        let size = CGSize(width: image.width, height: image.height)
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages
        let regionOfInterest = region.map { Self.normalized($0, in: size) }
        if let regionOfInterest {
            request.regionOfInterest = regionOfInterest
        }
        let configured = request
        let timeout = options.timeout
        let requested = ContinuousClock.now
        let observations = try await withTimeout(timeout) {
            try await slots.run {
                if options.prefersCompatibilityRecognition,
                   let recovered = try await CompatibilityTextRecognition.recognize(configured, on: image) {
                    options.trace?("  recognition backend: compatibility revision 2")
                    return recovered
                }
                return try await configured.perform(on: image)
            }
        }
        await RecognitionWarmup.shared.markCompleted(for: languages.map(\.minimalIdentifier))
        let read = ContinuousClock.now
        defer {
            if let trace = options.trace {
                let area = region.map { "\(Int($0.width))×\(Int($0.height))" } ?? "\(image.width)×\(image.height)"
                trace("  request \(languages.map(\.minimalIdentifier).joined(separator: "+")) \(area): \(Self.milliseconds(read - requested)) ms, lines \(Self.milliseconds(ContinuousClock.now - read)) ms")
            }
        }
        let place: (NormalizedRect) -> CGRect = { rect in
            if let regionOfInterest {
                rect.toImageCoordinates(from: regionOfInterest, imageSize: size, origin: .upperLeft)
            } else {
                rect.toImageCoordinates(size, origin: .upperLeft)
            }
        }
        let point: (NormalizedPoint) -> CGPoint = { point in
            if let regionOfInterest {
                point.toImageCoordinates(from: regionOfInterest, imageSize: size, origin: .upperLeft)
            } else {
                point.toImageCoordinates(size, origin: .upperLeft)
            }
        }
        return observations.compactMap { observation -> OCRLine? in
            guard let candidate = observation.topCandidates(1).first,
                  !Self.isTurnedOver(
                      candidate.string, topLeft: observation.topLeft, topRight: observation.topRight, bottomLeft: observation.bottomLeft,
                      confidence: candidate.confidence
                  )
            else { return nil }
            var box = place(observation.boundingBox)
            var corners: OCRLine.Corners? = OCRLine.Corners(
                topLeft: point(observation.topLeft), topRight: point(observation.topRight),
                bottomRight: point(observation.bottomRight), bottomLeft: point(observation.bottomLeft)
            )
            // Slices of the candidate's string keep its indices, so Vision's glyph boxes still apply.
            var kept = candidate.string[...]
            var text = candidate.string
            if box.width > box.height, let ink = InkProfile(image: image, box: box) {
                let glyphs = { (range: Range<String.Index>) in candidate.boundingBox(for: range).map { place($0.boundingBox) } }
                if let trimmed = Icons.trimmed(kept, ink: ink, lineHeight: box.height, glyph: glyphs) {
                    kept = trimmed.text
                    text = String(kept)
                    box = CGRect(x: trimmed.span.lowerBound, y: box.minY, width: trimmed.span.upperBound - trimmed.span.lowerBound, height: box.height)
                    corners = nil
                }
                if Spacing.mayNeedSpaces(kept), let em = Spacing.em(of: kept, glyphs: glyphs) {
                    text = Spacing.restored(kept, ink: ink, em: em) { glyphs($0)?.maxX }
                }
            }
            let direction: OCRLine.Direction?
            let wrapsToNextLine: Bool?
            if #available(macOS 26, *) {
                direction = OCRLine.Direction(observation.textDirection)
                wrapsToNextLine = observation.shouldWrapToNextLine
            } else {
                direction = nil
                wrapsToNextLine = nil
            }
            return OCRLine(
                text: text,
                box: box,
                confidence: candidate.confidence,
                direction: direction,
                wrapsToNextLine: wrapsToNextLine,
                corners: corners
            )
        }
    }

    /// Whether Vision turned a line over: read it upside down (its top left corner right of its top right and below its
    /// bottom left, in Vision's coordinates) and with its least confidence. Among the long lines of a dense wide screen
    /// it reads one so now and then, as letters of a sort ("Tan caon a n ae n en cao" for "26. The hidden orchard
    /// crosses"). Left out, the line is a gap like any other, read again alone (`fillGaps`). Text that is upside down in
    /// the picture reads with more confidence, and stays; so does a reading of a few characters, too short to tell from a
    /// mark that reads the same either way up: leaving those out too cost a real terminal screenshot half a point of its
    /// text, and the turned lines of the dense screen are 18 characters or longer.
    static func isTurnedOver(
        _ text: String, topLeft: NormalizedPoint, topRight: NormalizedPoint, bottomLeft: NormalizedPoint, confidence: Float
    ) -> Bool {
        topLeft.x > topRight.x && topLeft.y < bottomLeft.y && confidence < 0.5 && text.count { !$0.isWhitespace } >= 8
    }

    // MARK: Gaps

    /// Reads again, with each fallback model, the text regions the lines leave empty. The regions of one
    /// model queue through `RecognitionSlots`: a request costs about the same whatever its size,
    /// 60–170 ms, so repeated regions add up. The Latin model
    /// has read the whole page already (`page`), so its fallback takes that reading of each region
    /// instead of asking again: on the benchmark and the real screenshots, no region it read again was
    /// ever kept, and each such request cost 20–120 ms.
    private func fillGaps(
        in image: CGImage, lines: [OCRLine], rectangles: [CGRect], fallbacks: [[Locale.Language]],
        page: [OCRLine], hasLatinPage: Bool
    ) async throws -> [OCRLine] {
        var lines = lines
        let size = CGSize(width: image.width, height: image.height)
        var gaps = padded(merged(rectangles.filter { isMissing($0, given: lines) }), in: size)
        for languages in fallbacks where !gaps.isEmpty {
            var remaining: [CGRect] = []
            let reads = (hasLatinPage && languages == Self.english)
                ? gaps.map { region in page.filter { overlapFraction(of: $0.box, in: region) > 0.5 } }
                : try await readLines(in: image, languages: languages, regions: gaps)
            for (region, found) in zip(gaps, reads) {
                let earlier = lines.filter { overlapFraction(of: $0.box, in: region) > 0.5 }
                options.trace?("  gap \(languages.map(\.minimalIdentifier).joined(separator: "+")) \(Int(region.width))×\(Int(region.height)): read \(characterCount(found)) against \(characterCount(earlier))\(characterCount(found) > characterCount(earlier) ? ", kept" : "")")
                // Keep whichever pass read more of the region.
                if characterCount(found) > characterCount(earlier) {
                    lines.removeAll { overlapFraction(of: $0.box, in: region) > 0.5 }
                    lines += found
                } else {
                    remaining.append(region)
                }
            }
            gaps = remaining
        }
        return lines
    }

    /// Each region read with `languages`, side by side, in the regions' order.
    private func readLines(in image: CGImage, languages: [Locale.Language], regions: [CGRect]) async throws -> [[OCRLine]] {
        guard regions.count > 1 else {
            var reads: [[OCRLine]] = []
            for region in regions { reads.append(try await readLines(in: image, languages: languages, region: region)) }
            return reads
        }
        return try await withThrowingTaskGroup(of: (Int, [OCRLine]).self) { group in
            for (index, region) in regions.enumerated() {
                group.addTask { (index, try await readLines(in: image, languages: languages, region: region)) }
            }
            var reads = [[OCRLine]](repeating: [], count: regions.count)
            for try await (index, found) in group { reads[index] = found }
            return reads
        }
    }

    /// Where text is in the image, whatever its script, in pixels with a top-left origin.
    private func textRectangles(in image: CGImage) async throws -> [CGRect] {
        let size = CGSize(width: image.width, height: image.height)
        let request = DetectTextRectanglesRequest()
        return try await withTimeout(options.timeout) { try await request.perform(on: image) }
            .map { $0.boundingBox.toImageCoordinates(size, origin: .upperLeft) }
    }

    /// Whether the lines leave a text region empty, or cover it with far fewer characters than it holds
    /// (a model reading a script it does not know returns a few stray glyphs).
    private func isMissing(_ rectangle: CGRect, given lines: [OCRLine]) -> Bool {
        guard rectangle.width > 0, rectangle.height > 0 else { return false }
        var coveredWidth: CGFloat = 0
        var characters: CGFloat = 0
        for line in lines where line.box.intersects(rectangle) {
            let shared = line.box.intersection(rectangle)
            coveredWidth += shared.width
            characters += CGFloat(line.text.count) * shared.width / max(line.box.width, 1)
        }
        // Square CJK glyphs are about as wide as the line is tall; Latin text packs more characters.
        let expected = rectangle.width / (rectangle.height * 0.9)
        return coveredWidth < rectangle.width * 0.5 || characters < expected * 0.5
    }

    /// Vision never returns a line holding a single glyph, and its text detector skips such lines too, so
    /// the closing brackets of code, alone on their lines, go missing in every pass. The pixels still show
    /// them (`LoneGlyphs`), and the listing's own brackets say what each is (`withBrackets`).
    private func inferLoneBrackets(in lines: [OCRLine], image: CGImage) -> [OCRLine] {
        let ordered = ReadingOrder.sorted(lines)
        guard TextAssembler.isCodeListing(ordered) else { return lines }
        let widths = ordered.filter { !Script.containsCJK($0.text) && $0.text.count >= 4 }.map { $0.box.width / CGFloat($0.text.count) }.sorted()
        guard !widths.isEmpty else { return lines }
        let characterWidth = widths[widths.count / 2]
        let glyphs = LoneGlyphs.find(in: image, around: ordered, characterWidth: characterWidth)
        return Self.withBrackets(lines, glyphs: glyphs, characterWidth: characterWidth)
    }

    /// The lines of a code listing with the brackets Vision lost or misread, told by the listing's layout: a block
    /// closes in the column where the line that opened it starts.
    ///
    /// - A row holding a lone glyph nothing read (`glyphs`) becomes the closer of the bracket left open on the line
    ///   above it that starts in the same column.
    /// - So does a line read as "子" where a "{" is open in its column, or as "J" where a "[" is: what the Chinese
    ///   model makes of "}" and "]" alone on a line. Any other character alone on its line is the code's own (a
    ///   variable, an element of a list), whatever is open above it.
    /// - An opening brace read as "1", "l" or "I" at the end of its line ("else 1", ") l") is put back when the next
    ///   line is indented under it and the block closes in its column. "0 if done else 1" ends a statement and no
    ///   block: no line is indented under it, or nothing closes in its column.
    ///
    /// Nothing is guessed where no open bracket lines up, nor where a bracket of the code closes that one further
    /// down: a line under `let values = [` is an element when the "]" comes after it. A bracket in a string or a
    /// comment opens nothing (`codeBrackets`), and "//" starts a comment except where the listing is written as
    /// Python is (`isPythonLike`), which divides with it.
    static func withBrackets(_ lines: [OCRLine], glyphs: [CGRect], characterWidth: CGFloat) -> [OCRLine] {
        enum Row {
            case line(Int)
            case glyph(CGRect)
        }
        typealias Open = (bracket: Character, x: CGFloat)
        let pairs: [Character: Character] = ["{": "}", "[": "]", "(": ")"]
        // What the Chinese model makes of a closer alone on its line.
        let misread: [Character: Character] = ["子": "}", "J": "]"]
        let slashesComment = !isPythonLike(lines.map(\.text))
        var lines = lines
        let rows = (lines.indices.map { (box: lines[$0].box, row: Row.line($0)) } + glyphs.map { (box: $0, row: Row.glyph($0)) })
            .sorted { $0.box.minY < $1.box.minY }
        func isAligned(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < characterWidth * 0.6 }
        // The closer a line of one character is a misreading of.
        func misreadCloser(_ line: OCRLine) -> Character? {
            let text = TextAssembler.asCode(line.text).filter { !$0.isWhitespace }
            return text.count == 1 ? text.first.flatMap { misread[$0] } : nil
        }

        for (position, entry) in rows.enumerated() {
            guard case .line(let index) = entry.row, position + 1 < rows.count,
                  lines[index].text.range(of: #"\S [1lI]$"#, options: .regularExpression) != nil,
                  rows[position + 1].box.minX > entry.box.minX + characterWidth * 1.5,
                  let end = rows[(position + 1)...].first(where: { $0.box.minX < entry.box.minX + characterWidth * 0.6 }),
                  isAligned(end.box.minX, entry.box.minX) else { continue }
            let closes = switch end.row {
            case .glyph: true
            case .line(let closing): misreadCloser(lines[closing]) == "}" || TextAssembler.asCode(lines[closing].text).first == "}"
            }
            if closes { lines[index].text = String(lines[index].text.dropLast()) + "{" }
        }

        // Takes the brackets of a line on and off `open`, and gives how many of its closers found nothing to close.
        // A closer that starts its line closes the bracket opened in its column, when one is; any other, the innermost
        // of its kind.
        @discardableResult
        func take(_ index: Int, from open: inout [Open]) -> Int {
            let x = lines[index].box.minX
            var unmatched = 0
            for bracket in codeBrackets(TextAssembler.asCode(lines[index].text), slashesComment: slashesComment) {
                if pairs[bracket.character] != nil {
                    open.append((bracket.character, x))
                    continue
                }
                let isItsKind = { (opened: Open) in pairs[opened.bracket] == bracket.character }
                let inItsColumn = bracket.startsLine ? open.lastIndex { isItsKind($0) && isAligned($0.x, x) } : nil
                if let opener = inItsColumn ?? open.lastIndex(where: isItsKind) {
                    open.removeSubrange(opener...)
                } else {
                    unmatched += 1
                }
            }
            return unmatched
        }
        // Whether the code closes `open[opener]` itself on a row after `position`. Counted as closed here, by this
        // row, it then leaves a closer of the code with nothing to close. Where every closer further down still finds
        // a bracket (two opened on one line, and one "}" read after this row), this row is the closer the code lacks.
        func isClosedLater(_ opener: Int, of open: [Open], after position: Int) -> Bool {
            func unmatched(_ open: [Open]) -> Int {
                var open = open
                return rows[(position + 1)...].reduce(0) { count, entry in
                    guard case .line(let index) = entry.row else { return count }
                    return count + take(index, from: &open)
                }
            }
            return unmatched(Array(open[..<opener])) > unmatched(open)
        }

        var open: [Open] = []
        var inferred: [OCRLine] = []
        for (position, entry) in rows.enumerated() {
            // The bracket left open in this row's column, of the kind `closer` closes, that the code doesn't close itself.
            func opener(for closer: Character?) -> Int? {
                let index = open.lastIndex { isAligned($0.x, entry.box.minX) && (closer == nil || pairs[$0.bracket] == closer) }
                return index.flatMap { isClosedLater($0, of: open, after: position) ? nil : $0 }
            }
            switch entry.row {
            case .line(let index):
                if let closer = misreadCloser(lines[index]), let opener = opener(for: closer) {
                    open.removeSubrange(opener...)
                    lines[index].text = String(closer)
                } else {
                    take(index, from: &open)
                }
            case .glyph(let rectangle):
                guard let opener = opener(for: nil), let closer = pairs[open[opener].bracket] else { continue }
                open.removeSubrange(opener...)
                inferred.append(OCRLine(text: String(closer), box: rectangle, confidence: 0.3, direction: .leftToRight))
            }
        }
        return lines + inferred
    }

    /// The brackets of a line of code, left to right, and whether each starts the line. Those in a string (between two
    /// of the same quote; a quote with no partner on the line is an apostrophe or a lifetime) and those after `# `, or
    /// after `//` where that starts a comment (`slashesComment`), are text, and open nothing.
    static func codeBrackets(_ text: String, slashesComment: Bool = true) -> [(character: Character, startsLine: Bool)] {
        let characters = Array(text)
        func endOfString(from start: Int) -> Int? {
            var index = start + 1
            while index < characters.count {
                if characters[index] == "\\" {
                    index += 2
                } else if characters[index] == characters[start] {
                    return index
                } else {
                    index += 1
                }
            }
            return nil
        }
        var brackets: [(character: Character, startsLine: Bool)] = []
        var index = 0
        var startsLine = true
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if slashesComment, character == "/", next == "/" { break }
            if character == "#", next?.isWhitespace ?? true, index == 0 || characters[index - 1].isWhitespace { break }
            if "\"'`".contains(character), let end = endOfString(from: index) {
                index = end + 1
                startsLine = false
                continue
            }
            if "{}[]()".contains(character) { brackets.append((character, startsLine)) }
            if !character.isWhitespace { startsLine = false }
            index += 1
        }
        return brackets
    }

    /// Whether a listing is written as Python is, where "//" divides (`size // page_size`) and starts no comment: a
    /// line is a comment on "#", starts on `def` or `elif`, or opens a block on ":" (`if ready:`, `else:`; a `case`
    /// or a label of another language starts on none of these words).
    ///
    /// A line on "#!" tells by its interpreter: `#!/usr/bin/env node` starts a script whose comments are on "//". And
    /// a line that opens a block tells nothing where it reads as prose, three words or more of lowercase letters alone
    /// before its colon: a sentence of the page starts on such a word and ends on a colon too ("with the default
    /// settings:"). Code is shorter (`else:`, `except ValueError:`) or holds more than such words, a call, an
    /// operator, a name with a capital (`with open(path) as f:`). `for item in items:` reads as prose too, and what
    /// tells then is another line of the listing.
    static func isPythonLike(_ lines: [String]) -> Bool {
        lines.contains { text in
            let line = text.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#!") {
                // The interpreter is the last part of the path, or the word after `env`.
                let words = line.dropFirst(2).split(separator: " ").map { $0.split(separator: "/").last ?? $0 }
                let interpreter = words.first == "env" ? words.dropFirst().first { !$0.hasPrefix("-") } : words.first
                return interpreter?.hasPrefix("python") ?? false
            }
            if line.range(of: #"^(#( |$)|(def|elif) )"#, options: .regularExpression) != nil { return true }
            guard line.range(of: #"^(if|for|while|with|class|else|try|except|finally|async)\b.*:$"#, options: .regularExpression) != nil
            else { return false }
            let words = line.dropLast().split(whereSeparator: \.isWhitespace)
            return words.count < 3 || !words.allSatisfy { $0.allSatisfy(\.isLowercase) }
        }
    }

    // MARK: Latin lines on a CJK page

    /// On a page with CJK, the lines written in English alone are read by the Chinese model too, which has
    /// no language correction and confuses letter case ("Quick" as "QuICK", "copied" as "copiea"). Each
    /// such line takes the Latin model's reading of the same box from the page pass (Vision's two models
    /// find the same lines in prose). A line the page pass missed is read again in a strip that holds
    /// nothing else (`LineStrip`): with CJK in view, the Latin model's detector can miss whole lines. A
    /// line keeps its box, and its text changes only when the Latin reading is about as long. Code
    /// listings keep their own pass (`rereadCodeWithLatinModel`), which also finds lines the first missed.
    private func readLatinLines(_ lines: [OCRLine], page: [OCRLine], in image: CGImage) async throws -> [OCRLine] {
        guard !TextAssembler.isCodeListing(ReadingOrder.sorted(lines)) else { return lines }
        var lines = lines
        var unread: [Int] = []
        for index in lines.indices where lines[index].box.width > lines[index].box.height && Script.isLatinLine(lines[index].text) {
            if let pieces = Self.pieces(of: lines[index].box, in: page) {
                Self.adopt(pieces, at: index, in: &lines)
            } else {
                unread.append(index)
            }
        }
        let size = CGSize(width: image.width, height: image.height)
        guard !unread.isEmpty, let strip = LineStrip(source: image, crops: LineStrip.crops(for: unread, of: lines, in: size)) else {
            return lines
        }
        var rows = [Int: [OCRLine]]()
        for line in try await readLines(in: strip.image, languages: Self.english) {
            if let row = strip.row(of: line.box) { rows[row, default: []].append(line) }
        }
        for (row, index) in unread.enumerated() {
            if let pieces = rows[row] { Self.adopt(pieces, at: index, in: &lines) }
        }
        return lines
    }

    /// The page reading's lines that make up a box: those lying mostly inside it, when together they span
    /// most of its width.
    static func pieces(of box: CGRect, in page: [OCRLine]) -> [OCRLine]? {
        let inside = page.filter { candidate in
            let shared = candidate.box.intersection(box)
            guard !shared.isNull, candidate.box.width > 0, candidate.box.height > 0 else { return false }
            return shared.width * shared.height >= candidate.box.width * candidate.box.height * 0.7
        }
        let covered = inside.reduce(0) { $0 + $1.box.intersection(box).width }
        return inside.isEmpty || covered < box.width * 0.8 ? nil : inside
    }

    /// Puts the Latin reading in place of a line's text, left to right, if it is about as long (between
    /// 80% and 125% of the characters): a reading much shorter or longer is a misread of its own.
    static func adopt(_ pieces: [OCRLine], at index: Int, in lines: inout [OCRLine]) {
        let ordered = pieces.sorted { $0.box.minX < $1.box.minX }
        let text = ordered.map(\.text).joined(separator: " ")
        let before = lines[index].text.filter { !$0.isWhitespace }.count
        let after = text.filter { !$0.isWhitespace }.count
        guard !Script.containsCJK(text), after * 5 >= before * 4, after * 4 <= before * 5 else { return }
        let line = lines[index]
        lines[index] = OCRLine(
            text: text,
            box: line.box,
            confidence: ordered.map(\.confidence).min() ?? line.confidence,
            direction: line.direction,
            wrapsToNextLine: line.wrapsToNextLine,
            corners: line.corners
        )
    }

    // MARK: Code

    /// In code with CJK comments, the CJK model reads the code itself poorly (`url` as `ur1`, full-width
    /// brackets, braces as 子) and the Latin model cannot see past the comments. So each run of code lines
    /// between CJK lines is read again on its own with the Latin model, the runs side by side, right of the gutter
    /// whose line numbers went (`LineNumbers`), which would otherwise be read back in.
    private func rereadCodeWithLatinModel(in image: CGImage, lines: [OCRLine], rightOf gutter: CGFloat?) async throws -> [OCRLine] {
        let ordered = ReadingOrder.sorted(lines)
        guard TextAssembler.isCodeListing(ordered), ordered.contains(where: { Script.containsCJK($0.text) }) else { return lines }
        let size = CGSize(width: image.width, height: image.height)

        var blocks: [[OCRLine]] = [[]]
        for line in ordered {
            if Script.containsCJK(line.text) {
                blocks.append([])
            } else {
                blocks[blocks.count - 1].append(line)
            }
        }
        let cjkLines = ordered.filter { Script.containsCJK($0.text) }
        var kept = ordered.filter { Script.containsCJK($0.text) }
        var runs: [(block: [OCRLine], region: CGRect)] = []
        for block in blocks where !block.isEmpty {
            // The block's rows with some margin, but never reaching the CJK lines above or below.
            let union = block.dropFirst().reduce(block[0].box) { $0.union($1.box) }
            let rowHeight = block.map(\.box.height).min() ?? 0
            let ceiling = cjkLines.filter { $0.box.midY <= union.minY }.map(\.box.maxY).max() ?? 0
            let floor = cjkLines.filter { $0.box.midY >= union.maxY }.map(\.box.minY).min() ?? size.height
            let top = max(ceiling, union.minY - rowHeight * 0.4)
            let bottom = min(floor, union.maxY + rowHeight * 0.4)
            let left = max(union.minX - rowHeight, gutter ?? 0)
            let region = CGRect(x: left, y: top, width: union.maxX + rowHeight - left, height: bottom - top)
                .intersection(CGRect(origin: .zero, size: size))
            if region.isNull || region.height <= 0 {
                kept += block
            } else {
                runs.append((block, region))
            }
        }
        let reads = try await readLines(in: image, languages: Self.english, regions: runs.map(\.region))
        for ((block, region), found) in zip(runs, reads) {
            guard Self.isLatinReading(found, of: block) else { kept += block; continue }
            var retry: [OCRLine] = []
            if Self.needsCodeRetry(block, latin: found) {
                retry = try await rereadEnlargedCode(in: image, region: region)
            }
            kept += Self.reconcileCodeRows(block, latin: found, retry: retry)
        }
        return kept
    }

    /// Whether `found` is a Latin reading of `block`: no CJK, and about as much text.
    private static func isLatinReading(_ found: [OCRLine], of block: [OCRLine]) -> Bool {
        func count(_ lines: [OCRLine]) -> Int { lines.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count } }
        return !found.contains(where: { Script.containsCJK($0.text) }) && count(found) >= count(block) * 9 / 10
    }

    /// A separate crop can resolve delimiters that Vision loses in a region-of-interest reading.
    /// Keep the ordinary reading unless this independent observation agrees with the first model.
    private func rereadEnlargedCode(in image: CGImage, region: CGRect) async throws -> [OCRLine] {
        try Task.checkCancellation()
        let crop = region.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard Self.canEnlargeCode(crop), let source = image.cropping(to: crop),
              let context = CGContext(data: nil, width: source.width * 2, height: source.height * 2,
                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width * 2, height: source.height * 2))
        guard let enlarged = context.makeImage() else { return [] }
        do {
            return try await readLines(in: enlarged, languages: Self.english).map { observation in
                var observation = observation
                observation.box = observation.box.applying(CGAffineTransform(scaleX: 0.5, y: 0.5))
                    .offsetBy(dx: crop.minX, dy: crop.minY)
                return observation
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return []
        }
    }

    /// At most four million output pixels (16 MB), with neither dimension over 4096 pixels.
    static func canEnlargeCode(_ crop: CGRect) -> Bool {
        crop.width.isFinite && crop.height.isFinite && crop.width > 0 && crop.height > 0
            && crop.width <= 2048 && crop.height <= 2048 && crop.width * crop.height <= 1_000_000
    }

    private static func codePunctuation(_ text: String) -> String {
        String(TextAssembler.asCode(text).filter { "()[]{};".contains($0) })
    }

    private static func rowsOverlap(_ first: OCRLine, _ second: OCRLine) -> Bool {
        let shared = first.box.intersection(second.box)
        return !shared.isNull && shared.height > 0 && shared.width > 0
            && shared.height >= min(first.box.height, second.box.height) * 0.5
            && shared.width >= min(first.box.width, second.box.width) * 0.5
    }

    /// Reject split, merged and ambiguous observations: both directions must identify just this row.
    private static func matchingCodeRow(_ row: OCRLine, among candidates: [OCRLine], originals: [OCRLine]) -> OCRLine? {
        let matches = candidates.filter { rowsOverlap(row, $0) }
        guard matches.count == 1, let match = matches.first,
              originals.filter({ rowsOverlap($0, match) }).count == 1 else { return nil }
        return match
    }

    static func needsCodeRetry(_ original: [OCRLine], latin: [OCRLine]) -> Bool {
        original.contains { row in
            let signature = codePunctuation(row.text)
            guard !signature.isEmpty, row.text.contains(where: { $0.isLetter || $0.isNumber }),
                  let ordinary = matchingCodeRow(row, among: latin, originals: original) else { return false }
            return codePunctuation(ordinary.text) != signature
        }
    }

    /// Select whole observations, never guessed characters or fragments. The ordinary Latin reading
    /// keeps its casing unless the first model and a bounded independent retry agree on delimiters.
    static func reconcileCodeRows(_ original: [OCRLine], latin: [OCRLine], retry: [OCRLine]) -> [OCRLine] {
        var result = latin
        for row in original {
            let signature = codePunctuation(row.text)
            guard !signature.isEmpty else { continue }
            if let ordinary = matchingCodeRow(row, among: latin, originals: original),
               let alternative = matchingCodeRow(row, among: retry, originals: original),
               codePunctuation(ordinary.text) != signature,
               codePunctuation(alternative.text) == signature,
               !Script.containsCJK(alternative.text) {
                let before = row.text.filter { !$0.isWhitespace }.count
                let after = alternative.text.filter { !$0.isWhitespace }.count
                if after * 5 >= before * 4, after * 4 <= before * 5,
                   let index = result.firstIndex(of: ordinary) { result[index] = alternative }
            } else if !latin.contains(where: { rowsOverlap(row, $0) }) {
                let text = TextAssembler.asCode(row.text)
                if text.allSatisfy({ $0.isWhitespace || "()[]{};".contains($0) }) {
                    var retained = row
                    retained.text = text
                    result.append(retained)
                }
            }
        }
        return result
    }

    // MARK: Geometry

    /// Regions one line apart or closer, overlapping sideways, become one.
    private func merged(_ rectangles: [CGRect]) -> [CGRect] {
        var merged: [CGRect] = []
        for rectangle in rectangles.sorted(by: { $0.minY < $1.minY }) {
            if let last = merged.last,
               rectangle.minY - last.maxY < rectangle.height * 1.5,
               rectangle.minX < last.maxX, rectangle.maxX > last.minX {
                merged[merged.count - 1] = last.union(rectangle)
            } else {
                merged.append(rectangle)
            }
        }
        return merged
    }

    private func padded(_ rectangles: [CGRect], in size: CGSize) -> [CGRect] {
        let bounds = CGRect(origin: .zero, size: size)
        return rectangles.map { rectangle in
            let padding = min(rectangle.height, 40) * 0.5
            return rectangle.insetBy(dx: -padding, dy: -padding).intersection(bounds)
        }
    }

    private func characterCount(_ lines: [OCRLine]) -> Int {
        lines.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
    }

    /// How much of `box` lies inside `region`, from 0 to 1.
    private func overlapFraction(of box: CGRect, in region: CGRect) -> CGFloat {
        let shared = box.intersection(region)
        guard !shared.isNull, box.width > 0, box.height > 0 else { return 0 }
        return (shared.width * shared.height) / (box.width * box.height)
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(Double(seconds) * 1000 + Double(attoseconds) / 1e15)
    }

    /// A pixel rect with a top-left origin as Vision's normalized rect (bottom-left origin).
    private static func normalized(_ rect: CGRect, in size: CGSize) -> NormalizedRect {
        NormalizedRect(
            x: rect.minX / size.width,
            y: (size.height - rect.maxY) / size.height,
            width: rect.width / size.width,
            height: rect.height / size.height
        )
    }
}

/// Which pixel columns of a line hold ink, measured against the line's own background, so it works on
/// light and dark backgrounds alike.
struct InkProfile {
    /// The image x of the first column.
    let originX: Int
    let ink: [Bool]

    init(originX: Int, ink: [Bool]) {
        self.originX = originX
        self.ink = ink
    }

    /// The runs of columns with ink, in image x, left to right.
    var runs: [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        for (column, hasInk) in ink.enumerated() {
            if hasInk, start == nil { start = column }
            if !hasInk, let first = start {
                runs.append((originX + first)..<(originX + column))
                start = nil
            }
        }
        if let first = start { runs.append((originX + first)..<(originX + ink.count)) }
        return runs
    }

    init?(image: CGImage, box: CGRect) {
        let rect = box.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !rect.isNull, rect.width >= 2, rect.height >= 2, let cropped = image.cropping(to: rect) else { return nil }
        let width = Int(rect.width)
        let height = Int(rect.height)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The background is what the box's top and bottom rows mostly show.
        let edges = (Array(pixels[0..<width]) + Array(pixels[(height - 1) * width..<height * width])).sorted()
        let background = Int(edges[edges.count / 2])
        originX = Int(rect.minX)
        ink = (0..<width).map { x in
            (0..<height).contains { y in abs(Int(pixels[y * width + x]) - background) > 48 }
        }
    }

    /// The widest run of empty columns between `from` and `to` (image x).
    func widestGap(from: CGFloat, to: CGFloat) -> CGFloat {
        let start = max(0, Int(from) - originX)
        let end = min(ink.count, Int(to.rounded(.up)) - originX)
        guard start < end else { return 0 }
        var widest = 0
        var run = 0
        for column in start..<end {
            run = ink[column] ? 0 : run + 1
            widest = max(widest, run)
        }
        return CGFloat(widest)
    }
}

/// Puts back the spaces Vision drops where Chinese meets Latin letters or digits ("下午 3 点" read as
/// "下午3点", "24 px" as "24px"), going by the empty pixel columns at that spot rather than a style rule.
///
/// macOS text layout already leaves a gap of up to about 0.25 em between CJK and Latin where nobody
/// typed a space, so missing spaces use a 0.3 em cut unless the line supplies narrower spaced examples.
/// Japanese gets no spaces back at all: its automatic gap reaches 0.29 em, and Japanese
/// rarely puts spaces there anyway.
enum Spacing {
    /// Whether the text has a boundary Vision drops spaces at.
    static func mayNeedSpaces(_ text: Substring) -> Bool {
        text.contains(where: Script.isCJK) && text.contains(where: Script.isLatinOrDigit) && !text.contains(where: Script.isKana)
    }

    /// The width of a full-width character in this line: the median width Vision gives its CJK
    /// characters.
    static func em(of text: Substring, glyphs: (Range<String.Index>) -> CGRect?) -> CGFloat? {
        let widths = text.indices
            .filter { Script.isCJK(text[$0]) }
            .compactMap { glyphs($0..<text.index(after: $0))?.width }
            .sorted()
        return widths.isEmpty ? nil : widths[widths.count / 2]
    }

    /// Existing spaces stay unless the ink nearly touches. Missing spaces use the conservative
    /// 0.3 em cut, calibrated only when the same line supplies consistent spaced examples in both
    /// script directions. This also reads fonts whose typed space is narrower than 0.3 em.
    ///
    /// - Parameter boundary: the image x where a range of the text ends, if Vision knows it.
    static func restored(_ text: Substring, ink: InkProfile, em: CGFloat, boundary: (Range<String.Index>) -> CGFloat?) -> String {
        struct Gap {
            var width: CGFloat
            var hadSpace: Bool
            var direction: Int
        }
        var gaps: [String.Index: Gap] = [:]
        var previous: (character: Character, range: Range<String.Index>)?
        var spaced = false
        for index in text.indices {
            let character = text[index]
            if character.isWhitespace { spaced = true; continue }
            let range = index..<text.index(after: index)
            if let last = previous, isBoundary(last.character, character), let x = boundary(last.range) {
                let width = ink.widestGap(from: x - em * 0.45, to: x + em * 0.45)
                let direction = Script.isCJK(last.character) ? 1 : Script.isCJK(character) ? 2 : 0
                gaps[index] = Gap(width: width, hadSpace: spaced, direction: direction)
            }
            previous = (character, range)
            spaced = false
        }
        let anchors = gaps.values.filter { $0.hadSpace && $0.direction != 0 && $0.width > em * 0.2 }
        let widths = anchors.map(\.width).sorted()
        var addingThreshold = em * 0.3
        if widths.count >= 2, let narrowest = widths.first, let widest = widths.last,
           widest <= narrowest * 1.5, Set(anchors.map(\.direction)).count == 2 {
            let median = (widths[(widths.count - 1) / 2] + widths[widths.count / 2]) / 2
            addingThreshold = max(em * 0.2, min(addingThreshold, median * 0.8))
        }

        var output = ""
        var hasCharacter = false
        var spaceAfterPrevious = false
        for index in text.indices {
            let character = text[index]
            if character.isWhitespace {
                if !hasCharacter { output.append(character) } else { spaceAfterPrevious = true }
                continue
            }
            if let gap = gaps[index] {
                let threshold = gap.hadSpace ? em * 0.2 : gap.direction == 0 ? em * 0.3 : addingThreshold
                if gap.width > threshold { output.append(" ") }
            } else if spaceAfterPrevious {
                output.append(" ")
            }
            spaceAfterPrevious = false
            output.append(character)
            hasCharacter = true
        }
        if spaceAfterPrevious { output.append(" ") }
        return output
    }

    /// CJK next to a Latin letter or digit, or a digit next to a letter ("24px"), in either order.
    static func isBoundary(_ a: Character, _ b: Character) -> Bool {
        if Script.isCJK(a) && Script.isLatinOrDigit(b) || Script.isLatinOrDigit(a) && Script.isCJK(b) { return true }
        guard Script.isLatinOrDigit(a), Script.isLatinOrDigit(b) else { return false }
        return a.isNumber != b.isNumber
    }
}

extension VisionPipeline.Options {
    /// Options for a person's preferred languages, most preferred first (`Locale.preferredLanguages`
    /// gives identifiers such as `zh-Hans-CN`): the first Chinese or Japanese language leads the primary
    /// pass (Simplified Chinese when none is preferred), Korean gets a fallback pass when it is
    /// preferred, and English is always the last resort.
    public static func preferred(_ identifiers: [String] = Locale.preferredLanguages) -> Self {
        let english = Locale.Language(identifier: "en-US")
        let languages = identifiers.map { Locale.Language(identifier: Locale.Language(identifier: $0).maximalIdentifier) }
        let cjk = languages.first { $0.languageCode == .chinese || $0.languageCode == .japanese }
        let primary: Locale.Language = switch (cjk?.languageCode, cjk?.script) {
        case (.japanese?, _): Locale.Language(identifier: "ja-JP")
        case (.chinese?, .hanTraditional?): Locale.Language(identifier: "zh-Hant")
        default: Locale.Language(identifier: "zh-Hans")
        }
        var fallbacks: [[Locale.Language]] = []
        if languages.contains(where: { $0.languageCode == .korean }) {
            fallbacks.append([Locale.Language(identifier: "ko-KR"), english])
        }
        fallbacks.append([english])
        return Self(primaryLanguages: [primary, english], fallbackLanguages: fallbacks)
    }

    /// Options built from explicit user-configured BCP-47 language identifiers (for example `["ko-KR", "en-US"]`
    /// or `["ru-RU", "en-US"]`). When `identifiers` is empty, falls back to automatic `.preferred(preferred)`.
    public static func configured(_ identifiers: [String], fallback preferred: [String] = Locale.preferredLanguages) -> Self {
        let english = Locale.Language(identifier: "en-US")
        var seen = Set<String>()
        var explicit: [Locale.Language] = []
        for raw in identifiers {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let language = Locale.Language(identifier: trimmed)
            let key = language.minimalIdentifier.lowercased()
            if seen.insert(key).inserted {
                explicit.append(language)
            }
        }
        guard let first = explicit.first else {
            return .preferred(preferred)
        }
        var fallbacks: [[Locale.Language]] = []
        for secondary in explicit.dropFirst() where secondary.languageCode != .english && secondary.minimalIdentifier != first.minimalIdentifier {
            fallbacks.append([secondary, english])
        }
        if first.languageCode != .english {
            fallbacks.append([english])
        }
        return Self(primaryLanguages: explicit, fallbackLanguages: fallbacks)
    }
}

extension VisionPipeline {
    /// Loads the recognition models a pass uses before the first real request by reading a few rendered
    /// characters (a blank image might never reach the recognizer). Run it while the person is still
    /// selecting. Warmups never queue behind recognition or repeat successful work.
    /// - Returns: whether the models are warm, now or from before; false when a warmup couldn't run or finish.
    @concurrent @discardableResult
    public func prewarm() async -> Bool {
        guard let image = Self.warmupImage() else { return false }
        let sets = primaryIsCJK ? [options.primaryLanguages, Self.english] : [options.primaryLanguages]
        for languages in sets {
            do {
                let warmed = try await RecognitionWarmup.shared.run(for: languages.map(\.minimalIdentifier)) {
                    var request = RecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = false
                    request.recognitionLanguages = languages
                    let configured = request
                    return try await withTimeout(options.timeout) {
                        try await slots.runIfAvailable {
                            _ = try await configured.perform(on: image)
                            return true
                        } ?? false
                    }
                }
                guard warmed else { return false }
            } catch {
                // A cancelled, busy, or failed primary warmup must not add a Latin warmup behind it.
                return false
            }
        }
        return true
    }

    /// Forgets the warmups done so far, so `prewarm` warms both models again: something removed their compilation
    /// (Docs/perf.md › OCR — Vision's first reading after its cache is emptied).
    public static func forgetWarmups() async {
        await RecognitionWarmup.shared.forget()
    }

    private static func warmupImage() -> CGImage? {
        let width = 240
        let height = 64
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateUIFontForLanguage(.system, 28, "zh-Hans" as CFString) ?? CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        let text = NSAttributedString(string: "文字 Text", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 16, y: 20)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()
    }
}

extension VisionPipeline {
    /// `lines` (of `image`) with `formulas` in them, in reading order (`FormulaMerge`): what Vision made of each formula
    /// gives way to its LaTeX, and the text beside a formula is read again without it. The lines as they were when the
    /// pieces can't be read, and a row as it was when one of its pieces can't (`FormulaMerge.readings`).
    @concurrent
    public func lines(_ lines: [OCRLine], with formulas: [FormulaMerge.Formula], in image: CGImage) async -> [OCRLine] {
        let plan = FormulaMerge.plan(lines, formulas: formulas)
        guard plan.changes else { return lines }
        let size = CGSize(width: image.width, height: image.height)
        let crops = FormulaMerge.crops(plan, lines: lines, formulas: formulas, size: size) { InkProfile(image: image, box: $0) }
        do {
            let read = try await withTimeout(options.overallTimeout) {
                try await self.read(crops: crops.compactMap(\.self), in: image, latin: plan.latin)
            }
            let pieces = FormulaMerge.readings(read, crops: crops, plan: plan) { InkProfile(image: image, box: $0) }
            if let trace = options.trace, pieces.contains(where: { $0 == nil }) {
                trace("formulas: \(pieces.count { $0 == nil }) of \(pieces.count) pieces hold ink and read as nothing; their rows stay as they were")
            }
            return ReadingOrder.sorted(FormulaMerge.lines(lines, formulas: formulas, plan: plan, pieces: pieces))
        } catch {
            options.trace?("formulas: the pieces beside them couldn't be read: \(error)")
            return lines
        }
    }

    /// The text of each of `crops` of `image` (its pixels, top-left origin), each read alone: stacked in strips
    /// (`LineStrip`), a request a strip, with the Latin model when `latin`. Within a crop, what Vision reads as two lines
    /// is joined left to right.
    func read(crops: [CGRect], in image: CGImage, latin: Bool) async throws -> [String] {
        guard !crops.isEmpty else { return [] }
        var found = [Int: [OCRLine]]()
        for batch in LineStrip.batches(of: crops) {
            guard let strip = LineStrip(source: image, crops: Array(crops[batch])) else { continue }
            for read in try await readLines(in: strip.image, languages: (primaryIsCJK && latin) ? Self.english : options.primaryLanguages) {
                if let row = strip.row(of: read.box) { found[batch.lowerBound + row, default: []].append(read) }
            }
        }
        return crops.indices.map { index in
            let read = (found[index] ?? []).sorted { $0.box.minX < $1.box.minX }.map(\.text)
            return FormulaMerge.joined(read.map { ($0, false) })
        }
    }
}
