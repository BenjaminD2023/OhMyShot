import Foundation
import OMSCore
import zlib

nonisolated extension Canvas {
    /// Whether a line of `view` among `lines` says the view is where `reference` was: what it shows between the ends
    /// and outside the columns that stay put (a sidebar's text is where it was however the content moved), not
    /// plain, is where `reference` showed it, and no other line of `reference` shows it.
    func placed(_ view: Lines, by reference: Lines, within lines: Range<Int>) -> Bool {
        guard let index = PlacementIndex(reference: reference, rows: lines, parts: scrollingMiddle) else { return false }
        return lines.contains { index.anchors(view.line($0), at: $0) }
    }

    nonisolated private struct PlacementIndex {
        let parts: [Range<Int>]
        private var shown: [UInt32: Int] = [:]

        init?(reference: Lines, rows: Range<Int>, parts: [Range<Int>]) {
            guard !parts.isEmpty else { return nil }
            self.parts = parts
            for row in rows {
                guard let hash = hash(reference.line(row)) else { continue }
                shown[hash] = shown[hash] == nil ? row : -1
            }
        }

        func anchors(_ line: UnsafeRawPointer, at row: Int) -> Bool {
            guard let hash = hash(line) else { return false }
            return shown[hash] == row
        }

        private func hash(_ line: UnsafeRawPointer) -> UInt32? {
            let color = (line + parts[0].lowerBound).load(as: UInt32.self)
            var plain = true
            var hash: uLong = 0
            for part in parts {
                hash = crc32(hash, (line + part.lowerBound).assumingMemoryBound(to: UInt8.self), uInt(part.count))
                if plain { plain = Lines.isPlain(line + part.lowerBound, part.count) && (line + part.lowerBound).load(as: UInt32.self) == color }
            }
            return plain ? nil : UInt32(truncatingIfNeeded: hash)
        }
    }

    func stationaryInterior(_ view: Lines, by reference: Lines, movingBands: [Int], within rows: Range<Int>) -> Range<Int>? {
        let candidates = movingBands.isEmpty ? Array(bands.indices) : movingBands
        let movable = candidates.filter(isMovableBand)
        if !movable.isEmpty {
            return view.stationaryInterior(by: reference, bands: movable, within: rows) { row, part in
                row >= fixedRows.count || !fixedRows[row].contains { $0.overlaps(part.lowerBound * 4 ..< part.upperBound * 4) }
            }
        }
        let parts = movingPartsBetweenEnds()
        guard let index = PlacementIndex(reference: reference, rows: rows, parts: parts) else { return view.interior(between: []) }
        let anchors = rows.filter { row in
            guard row >= fixedRows.count || fixedRows[row].isEmpty else { return false }
            return index.anchors(view.line(row), at: row)
        }
        return view.interior(between: anchors)
    }

    private func isMovableBand(_ band: Int) -> Bool {
        let part = bands[band]
        let cells = part.lowerBound * 4 / Self.segmentBytes ... (part.upperBound * 4 - 1) / Self.segmentBytes
        return !cells.contains { stays[$0] || adrift[$0] } && cells.contains { movingSeen[$0] > 0 }
    }

    private func movingPartsBetweenEnds() -> [Range<Int>] {
        var parts: [Range<Int>] = []
        for run in scrollingMiddle {
            var start = run.lowerBound
            while start < run.upperBound {
                let segment = start / Self.segmentBytes, end = min(run.upperBound, (segment + 1) * Self.segmentBytes)
                defer { start = end }
                guard movingSeen[segment] > 0, !adrift[segment] else { continue }
                if let last = parts.last, last.upperBound == start { parts[parts.count - 1] = last.lowerBound..<end }
                else { parts.append(start..<end) }
            }
        }
        return parts
    }

    /// Neither a screen-fixed pixel nor content the moving reference failed to see unobscured
    /// can be replaced on the evidence of a stationary frame.
    func reconcile(_ repaints: [Lines.Repaint], view: Lines, reference: Lines, at position: Int) {
        let touched = view.apply(repaints, to: reference) { row, bytes in
            reconcileRow(view, reference: reference, row: row, at: position + row, bytes: bytes)
        }
        for row in touched {
            let index = position + row, number = Self.chunkNumber(of: index), slot = index - number * Self.chunkLines
            guard let chunk = chunks[number - base] else { continue }
            rehash(chunk.pixels.baseAddress + slot * lineBytes, chunk: chunk, slot: slot)
        }
    }

    private func reconcileRow(_ view: Lines, reference: Lines, row: Int, at index: Int, bytes: Range<Int>) -> Bool {
        let number = Self.chunkNumber(of: index)
        guard number >= base, number - base < chunks.count, let chunk = chunks[number - base] else { return false }
        let slot = index - number * Self.chunkLines
        guard chunk.states[slot] != 0, firstSnapshot != nil || firstLines?.contains(index) != true else { return false }
        let target = chunk.pixels.baseAddress + slot * lineBytes, old = reference.line(row), new = view.line(row)
        let fixed = row < fixedRows.count ? fixedRows[row] : []
        var changed = false
        for x in stride(from: bytes.lowerBound, to: bytes.upperBound, by: 4) {
            let segment = x / Self.segmentBytes, cell = slot * segments + segment
            guard !stays[segment], !adrift[segment], chunk.changes[cell] & (Self.video | Self.restless) == 0,
                  !fixed.contains(where: { $0.contains(x) }) else { continue }
            let before = old.load(fromByteOffset: x, as: UInt32.self), after = new.load(fromByteOffset: x, as: UInt32.self)
            let held = target.load(fromByteOffset: x, as: UInt32.self)
            guard before != after, held == before || held == after else { continue }
            target.storeBytes(of: after, toByteOffset: x, as: UInt32.self)
            old.storeBytes(of: after, toByteOffset: x, as: UInt32.self)
            chunk.support[cell] = Self.firstSupport
            chunk.loose[cell] = 0
            changed = true
        }
        return changed
    }

    static func placementSlot(in votes: [Int32], most: Int32, near expectedSlot: Int, reach: Int) -> Int? {
        var best = -1
        for slot in votes.indices where votes[slot] == most {
            if best < 0 || abs(slot - expectedSlot) < abs(best - expectedSlot) { best = slot }
        }
        var elsewhere: Int32 = 0
        for slot in votes.indices where abs(slot - best) > 16 { elsewhere = max(elsewhere, votes[slot]) }
        // Content repeating down the page lines up a period off as well: near where the view should be wins.
        var near = -1
        var nearVotes: Int32 = 0
        for slot in stride(from: max(0, expectedSlot - reach), to: min(votes.count, expectedSlot + reach + 1), by: 1) where votes[slot] > nearVotes {
            near = slot
            nearVotes = votes[slot]
        }
        if near >= 0, nearVotes >= 12, nearVotes * 2 >= most { return near }
        return elsewhere * 3 < most * 2 ? best : nil
    }
}
