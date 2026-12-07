import Accelerate
import Foundation
import OMSCore
import zlib

/// A view in line space: its lines along the axis (rows, or columns turned a quarter clockwise), each `length`
/// BGRA pixels, packed; hashed in bands across the line.
nonisolated final class Lines {
    struct Match: Equatable {
        /// How far the content moved: line `i` of the new view is line `i + offset` of the old.
        var offset: Int
        /// The new view's lines that agree with the old one's, from the first that says something to the last:
        /// the part that surely scrolls.
        var first: Int
        var end: Int
        /// The same, reaching on through the plain lines that agree next to it: blank content, most likely,
        /// though a plain part of a bar would agree as well.
        var from: Int
        var to: Int
        var movingBands: [Int]
        /// How many line parts voted for the offset.
        var votes = 0
        /// True when matched via perceptual pixel-MAD fallback (e.g. subpixel-antialiased horizontal scroll).
        var isFuzzy = false
        /// Estimated subpixel remainder in `[-0.5, 0.5]` around `offset` from quarter-pixel interpolation.
        var subpixelResidual: Double = 0
        /// Number of lines inside `first..<end` excused as changed-in-place (`agreement == 4`) during exact verify.
        var changedLines = 0

        /// The lines that came into view: after those that agree, or before them scrolling back.
        var arrived: Range<Int> { offset > 0 ? to ..< to + offset : from + offset ..< from }
        /// The view's part that scrolls: what agrees, and what came into view before or after it.
        var band: Range<Int> { min(arrived.lowerBound, from) ..< max(arrived.upperBound, to) }
    }

    enum Comparison: Equatable {
        case same(uncontested: Bool)
        case scrolled(Match)
        case lost
    }

    let count: Int
    let length: Int
    let turned: Bool
    let bands: [Range<Int>]
    /// The pixels at each end of a line left out of the bands.
    let inset: Int
    let pixels: PageBuffer
    /// Each band's hash of each line's part: `hashes[band * count + line]`.
    let hashes: UnsafeMutablePointer<UInt32>
    /// Whether that part is one color throughout: it says nothing about where it is.
    let plain: UnsafeMutablePointer<Bool>
    /// Each band's lines by hash, made when first asked for.
    private var indexes: [LineIndex]?
    /// Whether each line is what the buffer held before the last fill, its hashes as they were; and whether there
    /// was a fill before.
    private let kept: UnsafeMutablePointer<Bool>
    private var filled = false

    var lineBytes: Int { length * 4 }

    init?(count: Int, length: Int, margin: Int, turned: Bool = false) {
        guard count > 0, length > 0, let pixels = PageBuffer(byteCount: count * length * 4) else { return nil }
        self.count = count
        self.length = length
        self.turned = turned
        self.pixels = pixels
        inset = Self.inset(length: length, margin: margin)
        bands = Self.bands(length: length, margin: margin, turned: turned)
        hashes = .allocate(capacity: bands.count * count)
        plain = .allocate(capacity: bands.count * count)
        kept = .allocate(capacity: count)
    }

    deinit {
        hashes.deallocate()
        plain.deallocate()
        kept.deallocate()
    }

    static func make(_ pixels: UnsafeRawPointer, bytesPerRow: Int, width: Int, height: Int, turned: Bool, margin: Int, corners: ViewCorners?) -> Lines? {
        guard let lines = Lines(count: turned ? width : height, length: turned ? height : width, margin: margin, turned: turned) else { return nil }
        lines.fill(pixels, bytesPerRow: bytesPerRow, width: width, height: height, turned: turned, corners: corners)
        return lines
    }

    /// The pixels left out at each end of a line: `margin`, where there is room.
    static func inset(length: Int, margin: Int) -> Int {
        length - 2 * margin >= 32 ? margin : 0
    }

    /// The parts of a line hashed apart: leaving out `margin` pixels at each end where there is room.
    /// Horizontal scrolling (`turned == true`) uses finer bands across the viewport height so fixed top toolbars,
    /// bottom status bars, or single-row UI updates poison only edge bands instead of half the viewport.
    static func bands(length: Int, margin: Int, turned: Bool = false) -> [Range<Int>] {
        let inset = inset(length: length, margin: margin)
        let usable = length - 2 * inset
        let number = turned
            ? max(1, min(16, usable / 40))
            : max(1, min(6, usable / 160))
        return (0..<number).map { band in
            inset + usable * band / number ..< inset + usable * (band + 1) / number
        }
    }

    func line(_ index: Int) -> UnsafeMutableRawPointer {
        pixels.baseAddress + index * lineBytes
    }

    func rehash(_ row: Int) {
        for (band, range) in bands.enumerated() {
            (hashes[band * count + row], plain[band * count + row]) = Self.hash(line(row), band: range)
        }
        indexes = nil
    }

    /// Interior rows bracketed by distinctive, uniquely placed content, not by a bar or a control.
    func stationaryInterior(by reference: Lines, bands movable: [Int], within rows: Range<Int>, canAnchor: (Int, Range<Int>) -> Bool) -> Range<Int>? {
        guard !movable.isEmpty else { return nil }
        let anchors = rows.filter { row in
            guard movable.allSatisfy({ hashes[$0 * count + row] == reference.hashes[$0 * count + row] }) else { return false }
            return movable.contains { band in
                let slot = band * count + row
                return !plain[slot] && canAnchor(row, bands[band]) && reference.line(band: band, hash: hashes[slot]) == row
            }
        }
        return interior(between: anchors)
    }

    func interior(between anchors: [Int]) -> Range<Int>? {
        guard anchors.count >= max(8, Self.minimumOverlap(count)) else { return nil }
        return anchors[3] + 1 ..< anchors[anchors.count - 4]
    }

    struct Repaint: Hashable {
        struct Tile: Hashable {
            let rows: Range<Int>
            let columns: Range<Int>
            let hash: UInt32

            func connects(to next: Self) -> Bool {
                next.columns.lowerBound <= columns.upperBound + 4 && columns.lowerBound <= next.columns.upperBound + 4
                    && next.rows.lowerBound <= rows.upperBound + 4 && rows.lowerBound <= next.rows.upperBound + 4
            }
        }
        let rows: Range<Int>
        let columns: Range<Int>
        let tiles: [Tile]
    }

    private static let tileSize = 16

    /// A connected repaint is confirmed as a whole so a live image is not assembled from different
    /// animation frames. A simultaneous change elsewhere does not prevent a lazy image from settling.
    func repaints(since reference: Lines, within rows: Range<Int>, across columns: Range<Int>) -> [Repaint] {
        let stride = (length + Self.tileSize - 1) / Self.tileSize
        var changed = Set<Int>()
        for row in rows {
            markChangedTiles(in: row, across: columns, since: reference, stride: stride, in: &changed)
        }
        var cells: [Int: Repaint.Tile] = [:]
        for tile in changed {
            let x = tile % stride * Self.tileSize, y = tile / stride * Self.tileSize
            let from = max(x, columns.lowerBound, inset), to = min(x + Self.tileSize, columns.upperBound, length - inset)
            cells[tile] = repaintTile(since: reference, rows: max(y, rows.lowerBound)..<min(y + Self.tileSize, rows.upperBound),
                                      columns: from..<to)
        }
        var result: [Repaint] = []
        while let seed = changed.popFirst() {
            if let repaint = connectedRepaint(from: seed, cells: cells, stride: stride, remaining: &changed) {
                result.append(repaint)
            }
        }
        return result
    }

    private func markChangedTiles(in row: Int, across columns: Range<Int>, since reference: Lines, stride: Int, in changed: inout Set<Int>) {
        for (band, part) in bands.enumerated() where hashes[band * count + row] != reference.hashes[band * count + row] {
            let slice = part.clamped(to: columns)
            var x = slice.lowerBound
            while x < slice.upperBound {
                let tile = x / Self.tileSize, next = min(slice.upperBound, (tile + 1) * Self.tileSize)
                if memcmp(line(row) + x * 4, reference.line(row) + x * 4, (next - x) * 4) != 0 {
                    changed.insert(row / Self.tileSize * stride + tile)
                }
                x = next
            }
        }
    }

    private func repaintTile(since reference: Lines, rows: Range<Int>, columns: Range<Int>) -> Repaint.Tile {
        var left = length, right = 0, top = count, bottom = 0, hash: uLong = 0
        for row in rows {
            let old = reference.line(row).assumingMemoryBound(to: UInt32.self), new = line(row).assumingMemoryBound(to: UInt32.self)
            hash = crc32(hash, (line(row) + columns.lowerBound * 4).assumingMemoryBound(to: UInt8.self), uInt(columns.count * 4))
            var start = columns.lowerBound, end = columns.upperBound
            guard memcmp(new + start, old + start, columns.count * 4) != 0 else { continue }
            while new[start] == old[start] { start += 1 }
            while new[end - 1] == old[end - 1] { end -= 1 }
            left = min(left, start); right = max(right, end)
            top = min(top, row); bottom = max(bottom, row + 1)
        }
        return Repaint.Tile(rows: top..<bottom, columns: left..<right, hash: UInt32(truncatingIfNeeded: hash))
    }

    private func connectedRepaint(from seed: Int, cells: [Int: Repaint.Tile], stride: Int, remaining: inout Set<Int>) -> Repaint? {
        var region = [seed], visit = 0
        var left = length, right = 0, top = count, bottom = 0
        while visit < region.count {
            let tile = region[visit], part = cells[tile]!
            visit += 1
            left = min(left, part.columns.lowerBound); right = max(right, part.columns.upperBound)
            top = min(top, part.rows.lowerBound); bottom = max(bottom, part.rows.upperBound)
            for neighbor in [tile - 1, tile + 1, tile - stride, tile + stride] where remaining.contains(neighbor) {
                guard let next = cells[neighbor], part.connects(to: next) else { continue }
                remaining.remove(neighbor)
                region.append(neighbor)
            }
        }
        guard right - left >= Self.tileSize, bottom - top >= Self.tileSize / 2 else { return nil }
        return Repaint(rows: top..<bottom, columns: left..<right, tiles: region.sorted().map { cells[$0]! })
    }

    @discardableResult
    func apply(_ repaints: [Repaint], to reference: Lines, copying: (Int, Range<Int>) -> Bool) -> IndexSet {
        var touched = IndexSet()
        for repaint in repaints {
            for tile in repaint.tiles {
                let bytes = tile.columns.lowerBound * 4 ..< tile.columns.upperBound * 4
                for row in tile.rows where copying(row, bytes) {
                    touched.insert(row)
                }
            }
        }
        for row in touched { reference.rehash(row) }
        return touched
    }

    /// One flat color newly covering text or unbroken page background is an overlay, not evidence
    /// of a loaded image. A bounded, already-flat placeholder can itself settle to a flat color.
    func looksLikeCover(_ repaint: Repaint, over reference: Lines) -> Bool {
        var colors = CoverColors()
        for tile in repaint.tiles {
            for row in tile.rows {
                let old = reference.line(row).assumingMemoryBound(to: UInt32.self), new = line(row).assumingMemoryBound(to: UInt32.self)
                guard colors.hasUniformCover(in: tile.columns, old: old, new: new) else { return false }
            }
        }
        guard !colors.mixed, let before = colors.before else { return true }
        let x = (repaint.columns.lowerBound + repaint.columns.upperBound) / 2, y = (repaint.rows.lowerBound + repaint.rows.upperBound) / 2
        return [(x, repaint.rows.lowerBound - 1), (x, repaint.rows.upperBound), (repaint.columns.lowerBound - 1, y), (repaint.columns.upperBound, y)]
            .allSatisfy { column, row in
                column < 0 || column >= length || row < 0 || row >= count || reference.line(row).load(fromByteOffset: column * 4, as: UInt32.self) == before
            }
    }

    nonisolated private struct CoverColors {
        var before: UInt32?
        var after: UInt32?
        var mixed = false

        mutating func hasUniformCover(in columns: Range<Int>, old: UnsafePointer<UInt32>, new: UnsafePointer<UInt32>) -> Bool {
            for x in columns {
                if let after, after != new[x] { return false }
                after = new[x]
                if let before, before != old[x] { mixed = true }
                before = old[x]
            }
            return true
        }
    }

    /// Takes a view of `width` × `height` pixels as these lines: its rows, or its columns turned a quarter
    /// clockwise (each column then reads from the bottom up); past a window's rounded `corners`, filled.
    func fill(_ source: UnsafeRawPointer, bytesPerRow: Int, width: Int, height: Int, turned: Bool, corners: ViewCorners? = nil) {
        if turned {
            var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source), height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: bytesPerRow)
            var to = vImage_Buffer(data: pixels.baseAddress, height: vImagePixelCount(count), width: vImagePixelCount(length), rowBytes: lineBytes)
            var clear: [UInt8] = [0, 0, 0, 0]
            vImageRotate90_ARGB8888(&from, &to, UInt8(kRotate90DegreesClockwise), &clear, vImage_Flags(kvImageNoFlags))
            kept.update(repeating: false, count: count)
        } else {
            // A line the same as the buffer held keeps its hashes: a view where only a little changed since (a
            // spinner, a video) costs a comparison, not a copy and a hash.
            for row in 0..<count {
                let from = source + row * bytesPerRow
                kept[row] = filled && memcmp(line(row), from, lineBytes) == 0
                if !kept[row] { memcpy(line(row), from, lineBytes) }
            }
        }
        if let corners, !corners.isEmpty { fillCorners(corners, width: width, height: height, turned: turned) }
        filled = true
        rehashChangedLines()
    }

    private func fillCorners(_ corners: ViewCorners, width: Int, height: Int, turned: Bool) {
        corners.fill(width: width, height: height) { x, y in turned ? line(x) + (height - 1 - y) * 4 : line(y) + x * 4 }
        // Filled from the lines further in, which may have changed: hashed again.
        guard !turned else { return }
        let rows = corners.rows
        for row in 0 ..< min(rows.top, count) { kept[row] = false }
        for row in max(0, count - rows.bottom) ..< count { kept[row] = false }
    }

    private func rehashChangedLines() {
        for (band, range) in bands.enumerated() {
            for index in 0..<count where !kept[index] {
                (hashes[band * count + index], plain[band * count + index]) = Self.hash(line(index), band: range)
            }
        }
        indexes = nil
    }

    /// The hash of `band` (pixels across) of `line`, and whether that part is one color throughout. A view's lines are
    /// hashed by it, and so are the picture's (`Canvas`, after a line changes): a view is found in the picture by
    /// looking its hashes up among the picture's, so the two must agree bit for bit, and one function makes them.
    static func hash(_ line: UnsafeRawPointer, band: Range<Int>) -> (hash: UInt32, plain: Bool) {
        let start = line + band.lowerBound * 4, bytes = band.count * 4
        return (UInt32(truncatingIfNeeded: crc32(0, start.assumingMemoryBound(to: UInt8.self), uInt(bytes))), isPlain(start, bytes))
    }

    /// Whether `length` bytes of pixels are one color throughout.
    static func isPlain(_ bytes: UnsafeRawPointer, _ length: Int) -> Bool {
        length <= 4 || memcmp(bytes, bytes + 4, length - 4) == 0
    }

    /// The line of `band` with `hash`, when exactly one line that is not plain has it.
    func line(band: Int, hash: UInt32) -> Int? {
        if indexes == nil { indexes = makeIndexes() }
        return indexes?[band].line(of: hash)
    }

    /// Whether a line of `band` that is not plain has `hash`, one line or several.
    func holds(band: Int, hash: UInt32) -> Bool {
        if indexes == nil { indexes = makeIndexes() }
        return indexes?[band].holds(hash) ?? false
    }

    private func makeIndexes() -> [LineIndex] {
        bands.indices.map { band in LineIndex(hashes: hashes + band * count, plain: plain + band * count, count: count) }
    }

    /// How many of `lines` show something in a band that `other` does not show at the same place: not one color, nor
    /// what stayed put.
    func lines(saying lines: Range<Int>, besides other: Lines) -> Int {
        lines.count { line in
            bands.indices.contains { band in
                let slot = band * count + line
                return !plain[slot] && hashes[slot] != other.hashes[slot]
            }
        }
    }

    /// How many of `lines` show something in a band that `other` shows nowhere.
    func lines(newIn lines: Range<Int>, to other: Lines) -> Int {
        lines.count { line in
            bands.indices.contains { band in
                let slot = band * count + line
                return !plain[slot] && hashes[slot] != other.hashes[slot] && !other.holds(band: band, hash: hashes[slot])
            }
        }
    }

    /// How a new view lines up with an old one of the same size; `why` says what was found when it lines up
    /// with nothing, for the log. `expected`: how far the content moved the last time, which an offset nearly as
    /// good as the best wins with (content repeating down the page lines up a period off as well); `previousVotes`:
    /// how many line parts voted for it.
    static func compare(
        _ new: Lines, with old: Lines, movingBands: [Int] = [], content: Range<Int>? = nil, expected: Int? = nil,
        previousVotes: Int? = nil, avoiding: ((Match) -> Bool)? = nil, why: inout String
    ) -> Comparison {
        let count = new.count
        let bandCount = new.bands.count
        if memcmp(new.hashes, old.hashes, bandCount * count * 4) == 0 { return .same(uncontested: true) }
        // Each line that is not plain votes for the offset it is found at.
        let reach = count - minimumOverlap(count)
        guard reach > 0 else { return still(new, old, offset: 0) ? .same(uncontested: true) : .lost }
        var votes = [Int32](repeating: 0, count: 2 * count + 1)
        // Votes for moving at all: lines that stayed put (bars, a sidebar) say nothing about how far.
        var moved = 0
        for band in 0..<bandCount {
            for index in 0..<count where !new.plain[band * count + index] {
                guard let found = old.line(band: band, hash: new.hashes[band * count + index]) else { continue }
                votes[found - index + count] += 1
                if found != index { moved += 1 }
            }
        }
        var best = 0
        var most: Int32 = 0
        for offset in -reach...reach where offset != 0 && votes[offset + count] > most {
            best = offset
            most = votes[offset + count]
        }
        // Far fewer line parts find themselves at any offset than did when the content last scrolled: the view shows
        // mostly something else, jumped further than the view or changed.
        let collapsed = previousVotes.map { $0 >= 64 && Int(most) * 8 < $0 } ?? false
        // The offsets worth verifying: the best voted; a runner-up nearly as well voted (a sidebar that starts to
        // stick moves otherwise than the page, and can outvote it); and the voted one nearest the last offset.
        var candidates: [Int] = []
        if best != 0, most >= 6, Int(most) * 10 >= moved {
            candidates.append(best)
            var runnerUp = 0
            var second: Int32 = 0
            for offset in -reach...reach where offset != 0 && abs(offset - best) > 8 && votes[offset + count] > second {
                runnerUp = offset
                second = votes[offset + count]
            }
            if second >= 6, second * 2 >= most { candidates.append(runnerUp) }
            if let expected, expected != 0, abs(expected) <= reach {
                let window = max(8, abs(expected) / 2)
                var near = 0
                var nearVotes: Int32 = 0
                for offset in max(-reach, expected - window)...min(reach, expected + window) where offset != 0 && votes[offset + count] > nearVotes {
                    near = offset
                    nearVotes = votes[offset + count]
                }
                if nearVotes >= 6, nearVotes * 4 >= most, !candidates.contains(where: { abs($0 - near) <= 2 }) { candidates.append(near) }
            }
        }
        var held: [(match: Match, score: Int)] = []
        var failure: String?
        var behind: String?
        for candidate in candidates {
            switch verify(new, old, offset: candidate, previouslyMoving: movingBands, content: content, expected: expected, collapsed: collapsed) {
            case .holds(let match, let score): held.append((match, score))
            case .failed(let reason): failure = failure ?? "offset \(candidate) \(reason)"
            case .behind(let reason): behind = behind ?? "offset \(candidate) \(reason)"
            case .unmoved: break
            }
        }
        // Nothing voted for (content repeating down the view, a grid of cards alike, leaves no line unique): offsets
        // near the last one are tried as they are, nearest first.
        if held.isEmpty, failure == nil, behind == nil, let expected, expected != 0, most < 6 {
            let window = max(4, abs(expected) / 4)
            for distance in 0...window {
                for offset in distance == 0 ? [expected] : [expected - distance, expected + distance] where offset != 0 && abs(offset) <= reach {
                    if case .holds(var match, _) = verify(
                        new, old, offset: offset, previouslyMoving: movingBands, content: content, expected: expected, collapsed: collapsed
                    ) {
                        // On horizontal views, an unvoted offset that had to excuse >25% of the span as
                        // "changed in place" is typically subpixel-antialiased text whose solid badges/bars
                        // overlapped at a wrong offset — let `compareFuzzy` resolve it from actual pixels.
                        if new.turned, match.changedLines * 4 > max(1, match.end - match.first) { continue }
                        match.votes = Int(votes[offset + count])
                        return .scrolled(match)
                    }
                }
            }
        }
        // A scroller inside the page that took the gesture making the app scroll moves on its own: the page around
        // it is chosen before it whenever that lines up too.
        func finalizeExact(_ match: Match) -> Comparison {
            var chosen = match
            chosen.votes = Int(votes[chosen.offset + count])
            // If exact hashing on a horizontal view excused >25% of the matched span as "changed in place"
            // (which happens when subpixel-antialiased text produces brand-new hashes while a few solid badges or
            // dividers align at a wrong offset), cross-check with `compareFuzzy` and prefer it if pixel error is much lower.
            if new.turned, chosen.changedLines * 4 > max(1, chosen.end - chosen.first),
               let fuzzy = compareFuzzy(new, with: old, previouslyMoving: movingBands, content: content, expected: expected, avoiding: avoiding),
               abs(fuzzy.offset - chosen.offset) > 1 {
                let fuzzyErr = fuzzySpanError(new, old, offset: fuzzy.offset, subpixel: fuzzy.subpixelResidual, bands: fuzzy.movingBands, range: fuzzy.first..<fuzzy.end)
                let exactErr = fuzzySpanError(new, old, offset: chosen.offset, subpixel: 0, bands: fuzzy.movingBands, range: chosen.first..<chosen.end)
                if fuzzyErr * 1.4 < exactErr { return .scrolled(fuzzy) }
            }
            return .scrolled(chosen)
        }
        if let avoiding, let chosen = choose(held.filter { !avoiding($0.match) }, expected: expected) {
            return finalizeExact(chosen)
        }
        if let chosen = choose(held, expected: expected) {
            return finalizeExact(chosen)
        }
        // Horizontal text rendered with subpixel antialiasing (fractional trackpad/browser scroll) or periodic
        // column layouts (Kanban, tables) can miss exact CRC32 hashes even when pixel columns align tightly.
        if new.turned, let fuzzy = compareFuzzy(new, with: old, previouslyMoving: movingBands, content: content, expected: expected, avoiding: avoiding) {
            return .scrolled(fuzzy)
        }
        let isStill = still(new, old, offset: best)
        let tellingNew = (0..<bandCount * count).count { !new.plain[$0] }
        let tellingOld = (0..<bandCount * count).count { !old.plain[$0] }
        why = "best offset \(best) with \(most) votes of \(moved) for moving, \(failure ?? behind ?? "verified false"), still \(isStill); telling line parts \(tellingNew) new, \(tellingOld) old"
        // Bands moved by an offset that then failed to line up: something scrolled, which is never still.
        if failure != nil { return .lost }
        return isStill ? .same(uncontested: most < 6) : .lost
    }

    /// The offset that holds best, by how many lines that say something agree in how many bands; or one nearly as
    /// good nearer the last offset. With no last offset to go by (the first scroll), one that moved further the same
    /// way, holding at least half as well, wins: what sticks once a banner above it has gone (a header, the sidebars
    /// beside an article) moves only partway on the scroll that starts it, and a parallax picture less than the page,
    /// while the page itself moves furthest; the bands that sticks across can outscore the page's own.
    private static func choose(_ held: [(match: Match, score: Int)], expected: Int?) -> Match? {
        guard let top = held.max(by: { $0.score < $1.score }) else { return nil }
        guard let expected else {
            let further = held.filter {
                ($0.match.offset > 0) == (top.match.offset > 0) && abs($0.match.offset) > abs(top.match.offset) && $0.score * 2 >= top.score
            }
            return (further.max { abs($0.match.offset) < abs($1.match.offset) } ?? top).match
        }
        let near = held.filter { $0.score * 5 >= top.score * 4 }.min { abs($0.match.offset - expected) < abs($1.match.offset - expected) }
        return (near ?? top).match
    }

    /// The fewest lines two views must share for their offset to be trusted.
    static func minimumOverlap(_ count: Int) -> Int {
        min(count, max(16, count / 10))
    }

    /// Whether what changed did not move: more of the lines that say anything are where they were than where
    /// `offset` (the best voted) or any other offset would have them, and a good share are where they were. Lines
    /// alike both ways (a rule through blank rows) say nothing; lines new to the view (something changed in place)
    /// count only against a view where little stayed where it was, which scrolled too far to tell.
    private static func still(_ new: Lines, _ old: Lines, offset: Int) -> Bool {
        let count = new.count
        var telling = 0
        var kept = 0
        var moved = 0
        for band in 0..<new.bands.count {
            for index in 0..<count where !new.plain[band * count + index] || !old.plain[band * count + index] {
                let hash = new.hashes[band * count + index]
                let isKept = hash == old.hashes[band * count + index]
                let target = index + offset
                let carried = offset != 0 && target >= 0 && target < count && hash == old.hashes[band * count + target]
                if isKept, carried { continue }
                telling += 1
                if isKept {
                    kept += 1
                } else if carried {
                    moved += 1
                } else if !new.plain[band * count + index], let found = old.line(band: band, hash: hash), found != index {
                    moved += 1
                }
            }
        }
        return telling == 0 || (kept >= moved && kept * 5 >= telling)
    }

    /// What verifying an offset found.
    enum Verification {
        /// It holds: the lines that agree, and how many of them say something times the square of the bands that
        /// moved, for weighing offsets against each other.
        case holds(Match, score: Int)
        /// No band moved by it: nothing says the content moved that way.
        case unmoved
        /// Bands moved by it, but too little of the view lined up: something scrolled.
        case failed(String)
        /// Some bands moved by it while bands that moved before, or lines at an end, stayed where they were: a
        /// view partly repainted, or something moving inside a still one. Whether it is still tells which.
        case behind(String)
    }

    /// The lines that agree at `offset`, when enough do: the bands that move with it (a good share of their lines
    /// that testify agree), then the lines that agree in most of those bands, from the first run of them that says
    /// something to the last. Lines that changed in place (a playing video, an image loading, a band straddling a
    /// column that stays put and one that scrolls) say nothing either way; lines that stayed where they were, or
    /// moved otherwise, speak against it. `collapsed`: far fewer line parts found themselves than when the content
    /// last scrolled.
    private static func verify(
        _ new: Lines, _ old: Lines, offset: Int, previouslyMoving: [Int], content: Range<Int>?, expected: Int? = nil,
        collapsed: Bool = false
    ) -> Verification {
        let count = new.count
        let lower = max(0, -offset)
        let upper = min(count, count - offset)
        guard upper - lower >= minimumOverlap(count) else { return .unmoved }
        var moving: [Int] = []
        var conflicts = 0
        var totalAgree = 0
        var totalStationary = 0
        for band in 0..<new.bands.count {
            var agree = 0
            var stationary = 0
            var otherwise = 0
            for index in lower..<upper where !new.plain[band * count + index] {
                let hash = new.hashes[band * count + index]
                let carried = hash == old.hashes[band * count + index + offset]
                let kept = hash == old.hashes[band * count + index]
                // Repeating stationary patterns do not support either motion hypothesis.
                if carried, !kept {
                    agree += 1
                } else if kept, !carried {
                    if content?.contains(index) ?? true { stationary += 1 }
                } else if !carried, !kept, old.holds(band: band, hash: hash) {
                    otherwise += 1
                }
            }
            // A small animation surrounded by unmoving text must not become the page's motion.
            if agree >= 4, agree * 5 >= agree + stationary + otherwise, agree > stationary {
                moving.append(band)
                totalAgree += agree
                totalStationary += stationary
            }
            if previouslyMoving.contains(band), stationary >= max(16, (upper - lower) / 8), stationary > agree * 2 {
                conflicts += 1
            }
        }
        guard !moving.isEmpty else { return .unmoved }
        // A jump far from the last offset, after which what would have come into view is mostly just where it was:
        // nothing moved that far, something in the view changed to look like what was further on (a carousel's next
        // slide, the same picture elsewhere on the page). A genuine 1-period scroll of a repeating layout (Kanban
        // columns, calendar days, spreadsheet tables) still brings genuinely new text into the arriving strip and
        // leaves almost nothing stationary in the moving bands.
        let jump = abs(offset) * 4 >= count && expected.map { abs(offset - $0) > max(8, abs($0) / 2) } ?? true
        var arriving = 0
        var stayed = 0
        var arrivingNew = 0
        for index in jump ? (offset > 0 ? upper ..< count : 0 ..< lower) : 0 ..< 0 where content?.contains(index) ?? true {
            for band in moving where !new.plain[band * count + index] {
                arriving += 1
                let hash = new.hashes[band * count + index]
                if hash == old.hashes[band * count + index] {
                    stayed += 1
                } else if !old.holds(band: band, hash: hash) {
                    arrivingNew += 1
                }
            }
        }
        let periodicRealScroll = arrivingNew >= 16 && totalStationary * 10 < totalAgree
        if arriving >= 16, stayed * 2 >= arriving, !periodicRealScroll { return .unmoved }
        // Browser tiles can arrive at different offsets. Once several bands have moved together, do not
        // accept a frame in which half of them still show the previous offset. Wait for the repaint.
        guard conflicts < 2 || conflicts * 2 < previouslyMoving.count else { return .behind("left bands behind") }
        let needed = (moving.count * 2 + 2) / 3
        // 0: disagrees, 1: agrees (plain), 2: agrees and says something, 3: carried-alike (e.g. gridline), 4: changed in place.
        var agreement = [UInt8](repeating: 0, count: count)
        // Lines that stayed where they were in most bands that moved: tiles a frame late, from either end of the
        // part that scrolled before.
        var behind = [Bool](repeating: false, count: count)
        for index in lower..<upper {
            var agreeing = 0
            var telling = false
            var carriedTelling = 0
            var alikeTelling = 0
            var keptOnly = 0
            var against = 0
            var changed = 0
            for band in moving {
                let slot = band * count + index
                let hash = new.hashes[slot]
                let carried = hash == old.hashes[slot + offset]
                let isKept = hash == old.hashes[slot]
                if carried {
                    agreeing += 1
                    if !new.plain[slot] {
                        telling = true
                        carriedTelling += 1
                        if isKept { alikeTelling += 1 }
                    }
                } else if new.plain[slot], !old.plain[slot + offset] {
                    // Blank where the content would have moved to: it did not move there.
                    against += 1
                }
                if isKept {
                    if !carried, !new.plain[slot] { keptOnly += 1 }
                } else if !carried, !new.plain[slot] {
                    if old.holds(band: band, hash: hash) { against += 1 } else { changed += 1 }
                }
            }
            behind[index] = keptOnly >= needed
            // Parts that changed in place (a crossfading image beside tiles that scrolled) testify to nothing: the
            // line agrees when most of the rest does.
            let testifying = moving.count - changed
            let neededHere = (testifying * 2 + 2) / 3
            if testifying > 0, agreeing >= neededHere {
                if telling, alikeTelling == carriedTelling {
                    // What it shows is alike where it was and where it moved to: a rule through blank rows, a
                    // horizontal table gridline, or a bar whose pattern repeats at the scroll's distance.
                    agreement[index] = 3
                } else {
                    agreement[index] = telling ? 2 : 1
                }
            } else if keptOnly == 0, against == 0 {
                // Changed in place, as far as anything here tells (including plain-to-plain color change such as a
                // placeholder replaced by a loaded image's flat sky).
                agreement[index] = 4
            }
        }
        // Where the view shows mostly something else, what repeats on a page (a phrase, a reply link, the cards of a
        // grid) still lines up somewhere, with blank lines around it. An offset that half as many lines speak against
        // as say something for it is no scroll (where the content scrolled, a fifth as many at most).
        if collapsed {
            var against = 0
            var telling = 0
            for index in lower..<upper {
                if agreement[index] == 0 { against += 1 } else if agreement[index] == 2 { telling += 1 }
            }
            if against * 2 >= telling { return .failed("too little agrees for the votes lost") }
        }
        if let content {
            let limit = max(16, (upper - lower) / 8)
            var top = max(lower, content.lowerBound)
            while top < min(upper, content.upperBound), behind[top] { top += 1 }
            var bottom = min(upper, content.upperBound)
            while bottom > max(lower, content.lowerBound), behind[bottom - 1] { bottom -= 1 }
            if top - max(lower, content.lowerBound) >= limit || min(upper, content.upperBound) - bottom >= limit { return .behind("tiles left behind") }
        }
        func agrees(_ index: Int) -> Bool { agreement[index] == 1 || agreement[index] == 2 }
        func agreesOrAlike(_ index: Int) -> Bool { agreement[index] == 1 || agreement[index] == 2 || agreement[index] == 3 }
        // A run begins where a window of lines mostly agrees, some of them saying something.
        let window = min(8, max(2, (upper - lower) / 8))
        func solid(_ start: Int) -> Bool {
            var agreeing = 0
            var telling = 0
            for index in start..<start + window {
                if agreesOrAlike(index) { agreeing += 1 }
                if agreement[index] == 2 { telling += 1 }
            }
            return agreeing * 4 >= window * 3 && telling >= min(2, window)
        }
        var first: Int?
        var start = lower
        while start + window <= upper {
            if solid(start) { first = start; break }
            start += 1
        }
        guard var begin = first else { return .failed("no run lines up") }
        while agreement[begin] != 2 { begin += 1 }
        var last: Int?
        var end = upper - window
        while end >= begin {
            if solid(end) { last = end + window; break }
            end -= 1
        }
        guard var finish = last else { return .failed("no run lines up") }
        while finish > begin, agreement[finish - 1] != 2 { finish -= 1 }
        var agreeing = 0
        var silent = 0
        var changedLines = 0
        for index in begin..<finish {
            if agrees(index) {
                agreeing += 1
            } else if agreement[index] == 3 {
                silent += 1
            } else if agreement[index] == 4 {
                silent += 1
                changedLines += 1
            }
        }
        guard finish - begin >= window, agreeing * 2 >= finish - begin - silent else { return .failed("too few lines agree") }
        // In horizontal mode (`new.turned`), extend through carried-alike lines (e.g. empty spreadsheet cells with
        // continuous horizontal gridlines) whose exact non-plain hashes also occur inside the confirmed content
        // `begin..<finish`. Distinct repeating header/footer bars have hashes absent from the content interior and
        // still stop here; vertical mode keeps exact original boundary behavior for sidebar rules & overscroll.
        var interiorAlikeHashes: [Set<UInt32>]?
        func isInteriorContentAlike(_ index: Int) -> Bool {
            guard new.turned, agreement[index] == 3 else { return false }
            if interiorAlikeHashes == nil {
                var sets = Array(repeating: Set<UInt32>(), count: new.bands.count)
                for inner in begin..<finish where agreement[inner] == 3 {
                    for band in moving where !new.plain[band * count + inner] {
                        sets[band].insert(new.hashes[band * count + inner])
                    }
                }
                interiorAlikeHashes = sets
            }
            guard let sets = interiorAlikeHashes else { return false }
            var checked = 0
            for band in moving {
                if !new.plain[band * count + index] {
                    checked += 1
                    if !sets[band].contains(new.hashes[band * count + index]) { return false }
                } else if !sets[band].isEmpty {
                    // A band that carried gridlines inside the content went blank here: stop extending.
                    return false
                }
            }
            return checked > 0
        }
        var from = begin
        while from > lower, agrees(from - 1) || isInteriorContentAlike(from - 1) { from -= 1 }
        var to = finish
        while to < upper, agrees(to) || isInteriorContentAlike(to) { to += 1 }
        guard to - from >= minimumOverlap(count) else { return .failed("too short a run agrees") }
        // The page scrolls across more of the view than a sidebar that sticks, however dense the sidebar's text.
        let telling = (from..<to).count { agreement[$0] == 2 }
        return .holds(
            Match(offset: offset, first: begin, end: finish, from: from, to: to, movingBands: moving, changedLines: changedLines),
            score: telling * moving.count * moving.count
        )
    }

    // MARK: - Fuzzy Pixel-Level Matcher (Horizontal Subpixel & Repeating-Layout Fallback)

    /// Perceptual band-signature + pixel-MAD fallback used for horizontal scrolling when exact CRC32 hashes
    /// fail due to fractional-pixel font antialiasing or dense repeating column patterns. Strictly verified
    /// against both zero-motion and competing offsets so false offsets (which cause overlap or text compression)
    /// are rejected.
    private static func compareFuzzy(
        _ new: Lines, with old: Lines, previouslyMoving: [Int], content: Range<Int>?, expected: Int?,
        avoiding: ((Match) -> Bool)?
    ) -> Match? {
        let count = new.count
        let bandCount = new.bands.count
        let minOverlap = minimumOverlap(count)
        let reach = count - minOverlap
        guard reach > 0, bandCount > 0 else { return nil }

        // 4 coarse luminance buckets per band per column: insensitive to subpixel AA jitter, fast to compare.
        let bucketsPerBand = 4
        let strideSig = bandCount * bucketsPerBand
        func buildSignatures(_ lines: Lines) -> [UInt8] {
            var sig = [UInt8](repeating: 0, count: count * strideSig)
            let base = lines.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
            let rowBytes = lines.lineBytes
            sig.withUnsafeMutableBufferPointer { dst in
                guard let outPtr = dst.baseAddress else { return }
                for i in 0..<count {
                    let row = base + i * rowBytes
                    let outBase = outPtr + i * strideSig
                    for b in 0..<bandCount {
                        let range = lines.bands[b]
                        let span = range.count
                        let stepY = max(1, span / 16)
                        let bOut = outBase + b * bucketsPerBand
                        for k in 0..<bucketsPerBand {
                            let lo = range.lowerBound + span * k / bucketsPerBand
                            let hi = max(lo + 1, range.lowerBound + span * (k + 1) / bucketsPerBand)
                            var sum = 0, samples = 0
                            var p = lo
                            while p < hi {
                                let off = p * 4
                                sum += (Int(row[off]) * 29 + Int(row[off + 1]) * 150 + Int(row[off + 2]) * 77) >> 8
                                samples += 1
                                p += stepY
                            }
                            bOut[k] = UInt8(sum / max(1, samples))
                        }
                    }
                }
            }
            return sig
        }

        let newSig = buildSignatures(new)
        let oldSig = buildSignatures(old)

        return newSig.withUnsafeBufferPointer { newSigBuf in
            oldSig.withUnsafeBufferPointer { oldSigBuf in
                guard let nSigPtr = newSigBuf.baseAddress, let oSigPtr = oldSigBuf.baseAddress else { return nil }

                // Identify bands that actually changed at offset = 0 (filters out fixed top toolbars / bottom status bars).
                var activeBands: [Int] = []
                for b in 0..<bandCount {
                    var changedCols = 0
                    var diffSum = 0
                    let bOff = b * bucketsPerBand
                    for i in 0..<count {
                        var colDiff = 0
                        let base = i * strideSig + bOff
                        for k in 0..<bucketsPerBand {
                            colDiff += abs(Int(nSigPtr[base + k]) - Int(oSigPtr[base + k]))
                        }
                        diffSum += colDiff
                        if colDiff > 4 { changedCols += 1 }
                    }
                    // A band with meaningful change across the viewport is an active scrolling candidate.
                    if changedCols >= max(12, count / 16) && diffSum >= count * 2 {
                        activeBands.append(b)
                    }
                }
                guard !activeBands.isEmpty else { return nil }
                let activeBucketOffsets = activeBands.map { $0 * bucketsPerBand }

                // Exclude leading/trailing frozen columns (e.g. frozen spreadsheet row-header column) from SAD scoring.
                func colZeroDiff(_ i: Int) -> Int {
                    var d = 0
                    let base = i * strideSig
                    for bo in activeBucketOffsets {
                        let bOff = base + bo
                        d += abs(Int(nSigPtr[bOff]) - Int(oSigPtr[bOff]))
                            + abs(Int(nSigPtr[bOff + 1]) - Int(oSigPtr[bOff + 1]))
                            + abs(Int(nSigPtr[bOff + 2]) - Int(oSigPtr[bOff + 2]))
                            + abs(Int(nSigPtr[bOff + 3]) - Int(oSigPtr[bOff + 3]))
                    }
                    return d
                }
                let stillThreshold = activeBands.count * 2
                var activeStart = 0
                while activeStart < count - minOverlap, colZeroDiff(activeStart) <= stillThreshold { activeStart += 1 }
                var activeEnd = count
                while activeEnd > activeStart + minOverlap, colZeroDiff(activeEnd - 1) <= stillThreshold { activeEnd -= 1 }
                if activeEnd - activeStart < minOverlap * 2 {
                    activeStart = 0
                    activeEnd = count
                }
                let searchSpan = activeEnd - activeStart

                // Coarse signature SAD across candidate offsets (bounded column samples for O(1) scaling on Retina).
                let activeBucketCount = activeBands.count * bucketsPerBand
                func sigMAD(offset: Int) -> Double {
                    let lo = max(activeStart, activeStart - offset)
                    let hi = min(activeEnd, activeEnd - offset)
                    let overlap = hi - lo
                    guard overlap >= minOverlap else { return .infinity }
                    let colStep = max(2, overlap / 128)
                    var sum = 0
                    var samples = 0
                    var i = lo
                    while i < hi {
                        let nCol = nSigPtr + i * strideSig
                        let oCol = oSigPtr + (i + offset) * strideSig
                        for bo in activeBucketOffsets {
                            sum += abs(Int(nCol[bo]) - Int(oCol[bo]))
                                + abs(Int(nCol[bo + 1]) - Int(oCol[bo + 1]))
                                + abs(Int(nCol[bo + 2]) - Int(oCol[bo + 2]))
                                + abs(Int(nCol[bo + 3]) - Int(oCol[bo + 3]))
                        }
                        samples += 1
                        i += colStep
                    }
                    return Double(sum) / Double(max(1, samples * activeBucketCount))
                }

                let maxSearchOffset = min(reach, max(minOverlap, searchSpan - minOverlap))
                guard maxSearchOffset >= 1 else { return nil }
                let coarseStep = max(2, min(8, maxSearchOffset / 220))

                var scored: [(offset: Int, err: Double)] = []
                scored.reserveCapacity((2 * maxSearchOffset) / coarseStep + 24)
                var d = -maxSearchOffset
                while d <= maxSearchOffset {
                    if d != 0 {
                        let e = sigMAD(offset: d)
                        if e.isFinite { scored.append((d, e)) }
                    }
                    d += coarseStep
                }
                // Always probe small offsets (-16...16) at fine stride so slow trackpad scrolling on wide Retina
                // viewports never falls between coarse samples when `expected == nil`.
                let smallBound = min(16, maxSearchOffset)
                var small = -smallBound
                while small <= smallBound {
                    if small != 0 {
                        let e = sigMAD(offset: small)
                        if e.isFinite { scored.append((small, e)) }
                    }
                    small += 2
                }
                if let expected, expected != 0, abs(expected) <= maxSearchOffset {
                    let nearLo = max(-maxSearchOffset, expected - 16)
                    let nearHi = min(maxSearchOffset, expected + 16)
                    var near = nearLo
                    while near <= nearHi {
                        if near != 0 {
                            let e = sigMAD(offset: near)
                            if e.isFinite { scored.append((near, e)) }
                        }
                        near += 2
                    }
                }
                scored.sort { $0.err < $1.err }

                // Pick top distinct local minima separated by > 8px.
                var coarseTop: [Int] = []
                for item in scored {
                    if !coarseTop.contains(where: { abs($0 - item.offset) <= 8 }) {
                        coarseTop.append(item.offset)
                        if coarseTop.count >= 4 { break }
                    }
                }
                guard !coarseTop.isEmpty else { return nil }

                // Direct pixel-level MAD across active bands for fine 1px + quarter-pixel refinement.
                let newBase = new.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
                let oldBase = old.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
                let rowBytes = new.lineBytes

                func pixelMAD(offset: Int, subpixel: Double = 0, bands subset: [Int], range: Range<Int>, maxCols: Int) -> (mad: Double, weighted: Double) {
                    let neighborDelta = subpixel > 0 ? 1 : (subpixel < 0 ? -1 : 0)
                    let w1 = Int((abs(subpixel) * 256).rounded())
                    let w0 = 256 - w1
                    let lo = max(range.lowerBound, range.lowerBound - offset, range.lowerBound - offset - neighborDelta)
                    let hi = min(range.upperBound, range.upperBound - offset, range.upperBound - offset - neighborDelta)
                    let overlap = hi - lo
                    guard overlap >= minOverlap, !subset.isEmpty else { return (.infinity, .infinity) }
                    let colStep = max(1, overlap / maxCols)
                    var totalDiff = 0
                    var weightedDiff = 0
                    var totalPixels = 0
                    var i = lo
                    while i < hi {
                        let nRow = newBase + i * rowBytes
                        let oRow0 = oldBase + (i + offset) * rowBytes
                        let oRow1 = neighborDelta != 0 ? oldBase + (i + offset + neighborDelta) * rowBytes : oRow0
                        for b in subset {
                            let br = new.bands[b]
                            let stepY = max(1, br.count / 12)
                            var y = br.lowerBound
                            while y < br.upperBound {
                                let off = y * 4
                                let pxDiff: Int
                                if w1 == 0 {
                                    pxDiff = abs(Int(nRow[off]) - Int(oRow0[off]))
                                        + abs(Int(nRow[off + 1]) - Int(oRow0[off + 1]))
                                        + abs(Int(nRow[off + 2]) - Int(oRow0[off + 2]))
                                } else {
                                    let bInterp = (Int(oRow0[off]) * w0 + Int(oRow1[off]) * w1 + 128) >> 8
                                    let gInterp = (Int(oRow0[off + 1]) * w0 + Int(oRow1[off + 1]) * w1 + 128) >> 8
                                    let rInterp = (Int(oRow0[off + 2]) * w0 + Int(oRow1[off + 2]) * w1 + 128) >> 8
                                    pxDiff = abs(Int(nRow[off]) - bInterp)
                                        + abs(Int(nRow[off + 1]) - gInterp)
                                        + abs(Int(nRow[off + 2]) - rInterp)
                                }
                                totalDiff += pxDiff
                                // Penalize true hard stroke/color mismatches (> 50/channel) without inflating normal
                                // subpixel AA residuals, so differing digits inside repeating cards stand out clearly.
                                weightedDiff += pxDiff > 150 ? pxDiff * 4 : pxDiff
                                totalPixels += 1
                                y += stepY
                            }
                        }
                        i += colStep
                    }
                    let denom = Double(max(1, totalPixels * 3))
                    return (Double(totalDiff) / denom, Double(weightedDiff) / denom)
                }

                let searchRange = activeStart..<activeEnd
                let zero = pixelMAD(offset: 0, bands: activeBands, range: searchRange, maxCols: 160)
                guard zero.mad >= 1.5 else { return nil }

                // Refine each coarse peak over ±refineRadius using integer MAD first (fast), then resolve quarter-pixel
                // phase across [-0.75, +0.75] around the winning integer offset so 0.5px horizontal subpixel text shifts
                // match cleanly without spiking at 1px vertical glyph edges.
                var refined: [(offset: Int, mad: Double, weighted: Double, residual: Double)] = []
                let refineRadius = coarseStep + 2
                for seed in coarseTop {
                    var bestOff = seed
                    var bestErr = Double.infinity
                    let lo = max(-maxSearchOffset, seed - refineRadius)
                    let hi = min(maxSearchOffset, seed + refineRadius)
                    for cand in lo...hi where cand != 0 {
                        let score = pixelMAD(offset: cand, subpixel: 0, bands: activeBands, range: searchRange, maxCols: 120)
                        if score.weighted < bestErr {
                            bestErr = score.weighted
                            bestOff = cand
                        }
                    }
                    guard bestErr.isFinite else { continue }
                    if !refined.contains(where: { abs($0.offset - bestOff) <= 8 }) {
                        var finalOff = bestOff
                        var finalPhase = 0.0
                        var bestFull = (mad: Double.infinity, weighted: Double.infinity)
                        let probes: [(delta: Int, phase: Double)] = [
                            (-1, 0.25), (0, -0.5), (0, -0.25), (0, 0.0), (0, 0.25), (0, 0.5), (1, -0.25)
                        ]
                        for probe in probes {
                            let o = bestOff + probe.delta
                            guard o != 0, abs(o) <= maxSearchOffset else { continue }
                            let score = pixelMAD(offset: o, subpixel: probe.phase, bands: activeBands, range: searchRange, maxCols: 240)
                            if score.weighted < bestFull.weighted {
                                bestFull = score
                                finalOff = o
                                finalPhase = probe.phase
                            }
                        }
                        refined.append((finalOff, bestFull.mad, bestFull.weighted, finalPhase))
                    }
                }
                refined.sort { $0.weighted < $1.weighted }
                guard !refined.isEmpty else { return nil }

                // Verify candidates in order of lowest subpixel-compensated weighted pixel error.
                var verified: [(match: Match, err: Double)] = []
                for idx in refined.indices {
                    let cand = refined[idx]
                    let secondWeighted = refined.first { abs($0.offset - cand.offset) > 8 }?.weighted ?? zero.weighted
                    // Strict rejection of ambiguous / stationary / wrong-period offsets:
                    // 1. Plain unweighted subpixel-interpolated MAD must be tight (typical subpixel AA is 0.5–6/255).
                    // 2. Weighted error must beat stationary zero-offset error by >= 2.5×.
                    // 3. Weighted error must beat competing non-adjacent offsets by >= 1.6× (or match expected tightly).
                    guard cand.mad <= 14.0,
                          cand.weighted * 2.5 < zero.weighted,
                          cand.weighted * 1.6 < secondWeighted || (expected.map { abs(cand.offset - $0) <= 4 } == true && cand.mad <= 8.0) else {
                        continue
                    }
                    if let match = verifyFuzzy(
                        new, old, offset: cand.offset, residual: cand.residual,
                        previouslyMoving: previouslyMoving, content: content, searchRange: searchRange
                    ) {
                        verified.append((match, cand.weighted))
                    }
                }
                guard !verified.isEmpty else { return nil }
                if let avoiding, let preferred = verified.first(where: { !avoiding($0.match) }) {
                    return preferred.match
                }
                return verified[0].match
            }
        }
    }

    /// Pixel-level per-band and per-line verification for a fuzzy horizontal match, determining exact
    /// moving bands and frozen left/right column bounds (`first..end`, `from..to`).
    private static func verifyFuzzy(
        _ new: Lines, _ old: Lines, offset: Int, residual: Double,
        previouslyMoving: [Int], content: Range<Int>?, searchRange: Range<Int>
    ) -> Match? {
        let count = new.count
        let neighborDelta = residual > 0 ? 1 : (residual < 0 ? -1 : 0)
        let w1 = Int((abs(residual) * 256).rounded())
        let w0 = 256 - w1
        let lower = max(0, -offset)
        let upper = min(count, count - offset)
        let minOverlap = minimumOverlap(count)
        guard upper - lower >= minOverlap else { return nil }

        let newBase = new.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
        let oldBase = old.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
        let rowBytes = new.lineBytes

        // Select bands that truly moved by `offset + residual` (excluding fixed top/bottom chrome).
        var moving: [Int] = []
        var conflicts = 0
        let bandLo = max(lower, searchRange.lowerBound)
        let bandHi = min(upper, searchRange.upperBound)
        guard bandHi - bandLo >= minOverlap else { return nil }

        let bandColStep = max(2, (bandHi - bandLo) / 160)
        for b in 0..<new.bands.count {
            let br = new.bands[b]
            let stepY = max(1, br.count / 12)
            var movedDiff = 0
            var keptDiff = 0
            var samples = 0
            var i = bandLo
            while i < bandHi {
                let nRow = newBase + i * rowBytes
                let oIdx0 = i + offset
                let oIdx1 = min(count - 1, max(0, oIdx0 + neighborDelta))
                let oMoved0 = oldBase + oIdx0 * rowBytes
                let oMoved1 = oldBase + oIdx1 * rowBytes
                let oKept = oldBase + i * rowBytes
                var y = br.lowerBound
                while y < br.upperBound {
                    let off = y * 4
                    if w1 == 0 {
                        movedDiff += abs(Int(nRow[off]) - Int(oMoved0[off]))
                            + abs(Int(nRow[off + 1]) - Int(oMoved0[off + 1]))
                            + abs(Int(nRow[off + 2]) - Int(oMoved0[off + 2]))
                    } else {
                        let bI = (Int(oMoved0[off]) * w0 + Int(oMoved1[off]) * w1 + 128) >> 8
                        let gI = (Int(oMoved0[off + 1]) * w0 + Int(oMoved1[off + 1]) * w1 + 128) >> 8
                        let rI = (Int(oMoved0[off + 2]) * w0 + Int(oMoved1[off + 2]) * w1 + 128) >> 8
                        movedDiff += abs(Int(nRow[off]) - bI) + abs(Int(nRow[off + 1]) - gI) + abs(Int(nRow[off + 2]) - rI)
                    }
                    keptDiff += abs(Int(nRow[off]) - Int(oKept[off]))
                        + abs(Int(nRow[off + 1]) - Int(oKept[off + 1]))
                        + abs(Int(nRow[off + 2]) - Int(oKept[off + 2]))
                    samples += 1
                    y += stepY
                }
                i += bandColStep
            }
            let denom = Double(max(1, samples * 3))
            let mErr = Double(movedDiff) / denom
            let kErr = Double(keptDiff) / denom
            if kErr >= 1.5 && mErr <= 16.0 && mErr * 2.2 < kErr {
                moving.append(b)
            } else if previouslyMoving.contains(b) && kErr <= 1.5 && mErr > 8.0 {
                conflicts += 1
            }
        }
        guard !moving.isEmpty else { return nil }
        guard conflicts < 2 || conflicts * 2 < previouslyMoving.count else { return nil }

        // Per-line subpixel-compensated pixel agreement across moving bands to exclude frozen left/right bars.
        // 0: disagrees / stationary bar, 1: flat/repeating agrees, 2: telling moving agrees.
        var agreement = [UInt8](repeating: 0, count: count)
        var tellingCount = 0
        for i in lower..<upper {
            let nRow = newBase + i * rowBytes
            let oIdx0 = i + offset
            let oIdx1 = min(count - 1, max(0, oIdx0 + neighborDelta))
            let oMoved0 = oldBase + oIdx0 * rowBytes
            let oMoved1 = oldBase + oIdx1 * rowBytes
            let oKept = oldBase + i * rowBytes
            var mDiff = 0, kDiff = 0, samples = 0
            var bandAgree = 0
            var bandKept = 0
            var bandTelling = 0
            for b in moving {
                let br = new.bands[b]
                let stepY = max(1, br.count / 12)
                var bm = 0, bk = 0, bs = 0
                var y = br.lowerBound
                while y < br.upperBound {
                    let off = y * 4
                    if w1 == 0 {
                        bm += abs(Int(nRow[off]) - Int(oMoved0[off]))
                            + abs(Int(nRow[off + 1]) - Int(oMoved0[off + 1]))
                            + abs(Int(nRow[off + 2]) - Int(oMoved0[off + 2]))
                    } else {
                        let bI = (Int(oMoved0[off]) * w0 + Int(oMoved1[off]) * w1 + 128) >> 8
                        let gI = (Int(oMoved0[off + 1]) * w0 + Int(oMoved1[off + 1]) * w1 + 128) >> 8
                        let rI = (Int(oMoved0[off + 2]) * w0 + Int(oMoved1[off + 2]) * w1 + 128) >> 8
                        bm += abs(Int(nRow[off]) - bI) + abs(Int(nRow[off + 1]) - gI) + abs(Int(nRow[off + 2]) - rI)
                    }
                    bk += abs(Int(nRow[off]) - Int(oKept[off]))
                        + abs(Int(nRow[off + 1]) - Int(oKept[off + 1]))
                        + abs(Int(nRow[off + 2]) - Int(oKept[off + 2]))
                    bs += 1
                    y += stepY
                }
                mDiff += bm; kDiff += bk; samples += bs
                let bd = Double(max(1, bs * 3))
                let bmErr = Double(bm) / bd
                let bkErr = Double(bk) / bd
                if bmErr <= 18.0 {
                    bandAgree += 1
                    if bkErr > 2.5 && bmErr * 1.8 < bkErr { bandTelling += 1 }
                }
                if bkErr <= 1.5 && bmErr > 4.0 { bandKept += 1 }
            }
            let totalDenom = Double(max(1, samples * 3))
            let mErr = Double(mDiff) / totalDenom
            let kErr = Double(kDiff) / totalDenom
            let neededBands = (moving.count * 2 + 2) / 3
            if bandKept >= neededBands || (kErr <= 1.5 && mErr > 5.0) {
                agreement[i] = 0
            } else if bandAgree >= neededBands && mErr <= 18.0 {
                if bandTelling > 0 || (kErr > 2.5 && mErr * 1.8 < kErr) {
                    agreement[i] = 2
                    tellingCount += 1
                } else {
                    agreement[i] = 1
                }
            }
        }

        guard tellingCount >= max(8, minOverlap / 2) else { return nil }
        let window = min(8, max(2, (upper - lower) / 8))
        func solid(_ start: Int) -> Bool {
            var ag = 0, tel = 0
            for idx in start..<start + window {
                if agreement[idx] > 0 { ag += 1 }
                if agreement[idx] == 2 { tel += 1 }
            }
            return ag * 4 >= window * 3 && tel >= min(2, window)
        }
        var first: Int?
        var s = lower
        while s + window <= upper {
            if solid(s) { first = s; break }
            s += 1
        }
        guard var begin = first else { return nil }
        while agreement[begin] != 2 { begin += 1 }
        var last: Int?
        var e = upper - window
        while e >= begin {
            if solid(e) { last = e + window; break }
            e -= 1
        }
        guard var finish = last else { return nil }
        while finish > begin, agreement[finish - 1] != 2 { finish -= 1 }
        guard finish - begin >= window else { return nil }
        let spanAgree = (begin..<finish).count { agreement[$0] > 0 }
        // Strict continuity: at least 75% of the matched span must agree at pixel level.
        guard spanAgree * 4 >= (finish - begin) * 3 else { return nil }

        var from = begin
        while from > lower, agreement[from - 1] > 0 { from -= 1 }
        var to = finish
        while to < upper, agreement[to] > 0 { to += 1 }
        guard to - from >= minOverlap else { return nil }

        return Match(
            offset: offset, first: begin, end: finish, from: from, to: to,
            movingBands: moving, votes: tellingCount, isFuzzy: true, subpixelResidual: residual
        )
    }

    /// Weighted subpixel-compensated pixel error across `range` and `bands`, used to break ties when an exact-hash
    /// horizontal match excused a large fraction of the span as `changedLines`.
    private static func fuzzySpanError(
        _ new: Lines, _ old: Lines, offset: Int, subpixel: Double, bands subset: [Int], range: Range<Int>
    ) -> Double {
        let count = new.count
        let neighborDelta = subpixel > 0 ? 1 : (subpixel < 0 ? -1 : 0)
        let w1 = Int((abs(subpixel) * 256).rounded())
        let w0 = 256 - w1
        let lo = max(range.lowerBound, -offset, -offset - neighborDelta)
        let hi = min(range.upperBound, count - offset, count - offset - neighborDelta)
        guard hi > lo, !subset.isEmpty else { return .infinity }
        let newBase = new.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
        let oldBase = old.pixels.baseAddress.assumingMemoryBound(to: UInt8.self)
        let rowBytes = new.lineBytes
        let colStep = max(1, (hi - lo) / 200)
        var totalDiff = 0
        var totalPixels = 0
        var i = lo
        while i < hi {
            let nRow = newBase + i * rowBytes
            let oRow0 = oldBase + (i + offset) * rowBytes
            let oRow1 = neighborDelta != 0 ? oldBase + (i + offset + neighborDelta) * rowBytes : oRow0
            for b in subset {
                let br = new.bands[b]
                let stepY = max(1, br.count / 12)
                var y = br.lowerBound
                while y < br.upperBound {
                    let off = y * 4
                    let pxDiff: Int
                    if w1 == 0 {
                        pxDiff = abs(Int(nRow[off]) - Int(oRow0[off]))
                            + abs(Int(nRow[off + 1]) - Int(oRow0[off + 1]))
                            + abs(Int(nRow[off + 2]) - Int(oRow0[off + 2]))
                    } else {
                        let bI = (Int(oRow0[off]) * w0 + Int(oRow1[off]) * w1 + 128) >> 8
                        let gI = (Int(oRow0[off + 1]) * w0 + Int(oRow1[off + 1]) * w1 + 128) >> 8
                        let rI = (Int(oRow0[off + 2]) * w0 + Int(oRow1[off + 2]) * w1 + 128) >> 8
                        pxDiff = abs(Int(nRow[off]) - bI) + abs(Int(nRow[off + 1]) - gI) + abs(Int(nRow[off + 2]) - rI)
                    }
                    totalDiff += pxDiff > 150 ? pxDiff * 4 : pxDiff
                    totalPixels += 1
                    y += stepY
                }
            }
            i += colStep
        }
        return Double(totalDiff) / Double(max(1, totalPixels * 3))
    }
}

/// One band's lines by hash, for the lines that are not plain; a hash more than one line has finds none.
nonisolated struct LineIndex {
    private var keys: [UInt32]
    /// The line, -1 for an empty slot, -2 for a hash several lines share.
    private var lines: [Int32]
    private let mask: Int

    init(hashes: UnsafePointer<UInt32>, plain: UnsafePointer<Bool>, count: Int) {
        var size = 16
        while size < count * 2 { size <<= 1 }
        mask = size - 1
        keys = [UInt32](repeating: 0, count: size)
        lines = [Int32](repeating: -1, count: size)
        for index in 0..<count where !plain[index] {
            let hash = hashes[index]
            var slot = Int(hash) & mask
            while lines[slot] != -1, keys[slot] != hash { slot = (slot + 1) & mask }
            if lines[slot] == -1 {
                keys[slot] = hash
                lines[slot] = Int32(index)
            } else {
                lines[slot] = -2
            }
        }
    }

    func line(of hash: UInt32) -> Int? {
        var slot = Int(hash) & mask
        while lines[slot] != -1 {
            if keys[slot] == hash { return lines[slot] >= 0 ? Int(lines[slot]) : nil }
            slot = (slot + 1) & mask
        }
        return nil
    }

    /// Whether any line has `hash`, one or several.
    func holds(_ hash: UInt32) -> Bool {
        var slot = Int(hash) & mask
        while lines[slot] != -1 {
            if keys[slot] == hash { return true }
            slot = (slot + 1) & mask
        }
        return false
    }
}
