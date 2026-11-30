import CoreGraphics
import Foundation
import Testing
@testable import OMSCapture

extension ScrollStitcherTests {
    private static func forEachPixel(rows: Range<Int>, columns: Range<Int>, _ visit: (Int, Int) -> Void) {
        for y in rows {
            for x in columns { visit(x, y) }
        }
    }

    private static func lazyImageView(_ page: Page, at offset: Int, size: Int, hovered: Bool = false, spinner: UInt32? = nil) -> [UInt32] {
        view(page, at: offset, size: size, header: 18, footer: 20) { pixels, width, _ in
            let control: UInt32 = hovered ? 0xFFE1_7031 : 0xFF31_70E1
            forEachPixel(rows: 48..<82, columns: 448..<508) { x, y in pixels[y * width + x] = control }
            if let spinner { forEachPixel(rows: 172..<204, columns: 208..<246) { x, y in pixels[y * width + x] = spinner } }
            if hovered { for y in 214..<234 { pixels[y * width + 161] = 0xFF00_0000 } }
        }
    }

    @Test(arguments: [false, true]) func aStationaryLazyImageSettlesWithoutStampingControls(quiet: Bool) throws {
        let width = 640, size = 280, stop = 120, imageRows = 202..<268, imageColumns = 144..<408
        var page = Page(width: width, height: 760, seed: 831)
        Self.forEachPixel(rows: imageRows, columns: imageColumns) { x, y in page.pixels[y * width + x] = 0xFFE5_E7EB }
        let stitcher = Self.stitcher(width: width, height: size)
        var time = ContinuousClock.now
        stitcher.now = { time }
        Self.add(Self.lazyImageView(page, at: 0, size: size), to: stitcher)
        for offset in stride(from: 20, through: stop, by: 20) {
            #expect(Self.add(Self.lazyImageView(page, at: offset, size: size), to: stitcher) == .scrolled(offset: 20))
        }
        let before = Self.pixels(of: try #require(stitcher.picture()))
        var expected = before
        Self.forEachPixel(rows: imageRows, columns: imageColumns) { x, y in
            let color = 0xFF00_0000 | UInt32((x * 731 + y * 97) & 0xFF_FFFF)
            page.pixels[y * width + x] = color
            expected[y * width + x] = color
        }
        #expect(Self.add(Self.lazyImageView(page, at: stop, size: size, hovered: true, spinner: quiet ? nil : 0xFFB0_2010), to: stitcher) == .unchanged)
        #expect(Self.pixels(of: try #require(stitcher.picture())) == before)
        if quiet {
            time += .seconds(1)
        } else {
            #expect(Self.add(Self.lazyImageView(page, at: stop, size: size, hovered: true, spinner: 0xFF80_5040), to: stitcher) == .unchanged)
        }
        let result = Self.pixels(of: try #require(stitcher.takePicture()))
        let off = Self.differingRows(result, expected, width: width)
        #expect(off.isEmpty, "Differing rows: \(off.prefix(8)) of \(off.count); \(stitcher.summary)")
    }

    @Test func repeatedPartlyRepaintedFramesDoNotRepairTheStationaryCanvas() throws {
        let width = 1200, size = 340
        let page = Page(width: width, height: 800)
        let stitcher = Self.stitcher(width: width, height: size)
        Self.add(Self.view(page, at: 0, size: size), to: stitcher)
        let last = Self.view(page, at: 40, size: size)
        #expect(Self.add(last, to: stitcher) == .scrolled(offset: 40))
        let before = Self.pixels(of: try #require(stitcher.picture()))
        var torn = last
        let moved = Self.view(page, at: 76, size: size)
        Self.forEachPixel(rows: 82..<246, columns: 0..<600) { x, y in torn[y * width + x] = moved[y * width + x] }
        for _ in 0..<3 {
            let step = Self.add(torn, to: stitcher)
            #expect(step == .lost || step == .unchanged)
        }
        #expect(Self.pixels(of: try #require(stitcher.takePicture())) == before)
    }

    @Test(arguments: [false, true]) func aLazyImageCanSettleInTheSeedViewport(preferHorizontal: Bool) throws {
        let width = 440, height = 260, offset = 50
        var page = Page(width: 680, height: height, seed: 29)
        let loaded = Self.view(page, at: offset, size: width, sideways: true)
        Self.forEachPixel(rows: 76..<158, columns: offset + 112 ..< offset + 318) { x, y in page.pixels[y * page.width + x] = 0xFFE5_E7EB }
        let initial = Self.view(page, at: offset, size: width, sideways: true)
        let stitcher = Self.stitcher(width: width, height: height)
        if preferHorizontal { stitcher.preferredAxis = .horizontal }
        var time = ContinuousClock.now
        stitcher.now = { time }
        #expect(Self.add(initial, to: stitcher) == .started)
        var repaint = loaded
        for y in 40..<54 { repaint[y * width + 72] = 0xFF00_0000 }
        #expect(Self.add(repaint, to: stitcher) == .unchanged)
        #expect(stitcher.axis == nil)
        #expect(Self.pixels(of: try #require(stitcher.picture())) == initial)
        time += .seconds(1)
        if !preferHorizontal {
            #expect(Self.pixels(of: try #require(stitcher.takePicture())) == loaded)
        } else {
            #expect(Self.pixels(of: try #require(stitcher.picture())) == loaded)
            let held = Page(width: page.width, height: height, seed: 29)
            let delta = 64
            #expect(Self.add(Self.view(held, at: offset + delta, size: width, sideways: true), to: stitcher) == .scrolled(offset: delta))
            let picture = try #require(stitcher.takePicture())
            #expect(Self.pixels(of: picture) == Self.view(held, at: offset, size: width + delta, sideways: true))
        }
    }

    @Test func aStationaryFlatHoverDoesNotReplaceTheSeed() throws {
        let width = 400, size = 260
        let first = Page(width: width, height: size, seed: 53).pixels
        var hovered = first
        Self.forEachPixel(rows: 100..<152, columns: 140..<254) { x, y in hovered[y * width + x] = 0xFFDD_E8FF }
        let stitcher = Self.stitcher(width: width, height: size)
        var time = ContinuousClock.now
        stitcher.now = { time }
        Self.add(first, to: stitcher)
        #expect(Self.add(hovered, to: stitcher) == .unchanged)
        time += .seconds(1)
        #expect(Self.pixels(of: try #require(stitcher.takePicture())) == first)
    }

    @Test func anUnplacedFrameDiscardsAnUnconfirmedRepaint() throws {
        let width = 400, size = 280
        let page = Page(width: width, height: 1500, seed: 81)
        let stitcher = Self.stitcher(width: width, height: size)
        var time = ContinuousClock.now
        stitcher.now = { time }
        Self.add(Self.view(page, at: 0, size: size), to: stitcher)
        #expect(Self.add(Self.view(page, at: 48, size: size), to: stitcher) == .scrolled(offset: 48))
        let before = Self.pixels(of: try #require(stitcher.picture()))
        let candidate = Self.view(page, at: 48, size: size) { pixels, width, _ in
            Self.forEachPixel(rows: 90..<160, columns: 130..<240) { x, y in pixels[y * width + x] = 0xFF20_3040 | UInt32(x ^ y) }
        }
        #expect(Self.add(candidate, to: stitcher) == .unchanged)
        time += .seconds(1)
        #expect(Self.add(Self.view(page, at: 1080, size: size), to: stitcher) == .lost)
        time += .seconds(1)
        #expect(Self.pixels(of: try #require(stitcher.takePicture())) == before)
    }

    @Test(arguments: [false, true]) func aBlankStretchIsBridgedAtTheLeadingEdge(sideways: Bool) throws {
        let cross = 220, size = 200, block = 400, blank = 480, header = 16, footer = 20
        let tall = Self.blankStretches(width: cross, block: block, blank: blank)
        let page = sideways ? Self.transposed(tall) : tall
        let stitcher = Self.stitcher(width: sideways ? size : cross, height: sideways ? cross : size)
        Self.scrollToLeadingEdge(with: stitcher, from: tall.height - size) { offset in
            Self.view(page, at: offset, size: size, sideways: sideways, header: header, footer: footer)
        }
        let picture = try #require(stitcher.takePicture())
        let pixels = Self.pixels(of: picture)
        let result = sideways ? (0..<picture.width).flatMap { x in (0..<cross).map { y in pixels[y * picture.width + x] } } : pixels
        var end = header
        for start in [0, block + blank, 2 * (block + blank)] {
            let rows = max(header, start) ..< min(tall.height - footer, start + block)
            let location = Self.find(rows, of: tall, in: result, from: end)
            let found = try #require(location, "\(stitcher.summary); block at \(start)")
            if start == 0 { #expect(found == header) }
            else {
                #expect(found > end && found - end <= size)
                #expect(result[end * cross ..< found * cross].allSatisfy { $0 == Self.white })
            }
            end = found + rows.count
        }
        #expect(result.count / cross == end + footer)
    }

    private static func transposed(_ page: Page) -> Page {
        var wide = Page(width: page.height, height: page.width)
        forEachPixel(rows: 0..<page.width, columns: 0..<page.height) { x, y in
            wide.pixels[y * page.height + x] = page.pixels[x * page.width + y]
        }
        return wide
    }

    private static func scrollToLeadingEdge(with stitcher: ScrollStitcher, from start: Int, view: (Int) -> [UInt32]) {
        var offset = start
        add(view(offset), to: stitcher)
        var lost = false, inBlank = false, stretches = 0
        while offset > 0 {
            offset = max(0, offset - 20)
            let step = add(view(offset), to: stitcher)
            #expect(!(lost && step == .lost), "Consecutive lost frames at \(offset)")
            if case .scrolled(let delta) = step { #expect(delta < 0) }
            if !inBlank && stitcher.isInBlank { stretches += 1 }
            lost = step == .lost
            inBlank = stitcher.isInBlank
        }
        #expect(stretches == 2 && !inBlank)
    }

    @Test(arguments: [false, true], [false, true]) func relocationCannotBypassThePictureLimit(leading: Bool, byBytes: Bool) throws {
        let width = 128
        var page = Page(width: width, height: 1400)
        Self.forEachPixel(rows: 0..<page.height, columns: 0..<width) { x, y in page.pixels[y * width + x] = 0xFF00_0000 | UInt32(y * 1024 + x) }
        for limited in [false, true] {
            try checkRelocation(in: page, limited: limited, leading: leading, byBytes: byBytes)
        }
    }

    private func checkRelocation(in page: Page, limited: Bool, leading: Bool, byBytes: Bool) throws {
        let width = page.width, size = 200
        let bound = limited ? 900 : 1400
        let stitcher = ScrollStitcher(width: width, height: size, pixelsPerPoint: 1, colorSpace: Self.space,
                                      maxBytes: byBytes ? bound * width * 4 : 1 << 30, maxLength: byBytes ? 50_000 : bound)
        Self.add(Self.view(page, at: 400, size: size), to: stitcher)
        for offset in stride(from: 500, through: 900, by: 100) {
            #expect(Self.add(Self.view(page, at: offset, size: size), to: stitcher) == .scrolled(offset: 100))
        }
        if !leading { #expect(Self.add(Self.view(page, at: 400, size: size), to: stitcher) == .scrolled(offset: -500)) }
        let before = Self.pixels(of: try #require(stitcher.picture()))
        let summary = stitcher.summary
        let step = Self.add(Self.view(page, at: leading ? 250 : 1050, size: size), to: stitcher)
        if limited {
            #expect(step == .full && stitcher.isFull)
            #expect(stitcher.summary == summary + ", full")
            #expect(Self.pixels(of: try #require(stitcher.takePicture())) == before)
        } else {
            #expect(step == .scrolled(offset: leading ? -650 : 650))
            #expect(stitcher.pictureSize.height == 850)
        }
    }

    @Test func anOverLimitFirstScrollLeavesTheFirstFrameIntact() throws {
        let page = Page(width: 240, height: 600)
        let stitcher = Self.stitcher(width: 240, height: 180, maxLength: 220)
        let first = Self.view(page, at: 80, size: 180)
        #expect(Self.add(first, to: stitcher) == .started)
        #expect(Self.add(Self.view(page, at: 160, size: 180), to: stitcher) == .full)
        #expect(stitcher.isFull && stitcher.axis == nil)
        #expect(Self.pixels(of: try #require(stitcher.takePicture())) == first)
    }

    @Test func aSeedThatExceedsTheByteBudgetIsNotAllocated() {
        let stitcher = ScrollStitcher(width: 40, height: 32, pixelsPerPoint: 1, colorSpace: Self.space, maxBytes: 40 * 32 * 4 - 1)
        #expect(Self.add(Array(repeating: Self.white, count: 40 * 32), to: stitcher) == .full)
        #expect(stitcher.isFull && stitcher.takePicture() == nil)
    }
}
