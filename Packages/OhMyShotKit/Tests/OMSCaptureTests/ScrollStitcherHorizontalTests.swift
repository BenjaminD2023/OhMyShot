import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import OMSCapture

/// Complex real-world horizontal scrolling scenarios: wide tables/spreadsheets with gridlines and frozen chrome,
/// code editors with sparse lines, repeating Kanban/calendar cards, CoreText horizontal text with subpixel
/// rendering, fixed top/bottom bars, moving horizontal scrollbars, and back-and-forth scrolling.
nonisolated struct ScrollStitcherHorizontalTests {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let white: UInt32 = 0xFFFF_FFFF

    private static func makeContext(width: Int, height: Int, pixels: inout [UInt32]) -> CGContext {
        pixels.withUnsafeMutableBytes { buf in
            CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
        }
    }

    /// Renders crisp horizontal CoreText text (Latin + CJK + digits) directly into a BGRA pixel buffer.
    private static func renderTextCanvas(
        width: Int,
        height: Int,
        background: UInt32 = 0xFFFF_FFFF,
        draw: (CGContext) -> Void
    ) -> [UInt32] {
        var pixels = [UInt32](repeating: background, count: width * height)
        pixels.withUnsafeMutableBytes { buf in
            let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            // Flip to top-left origin so drawing matches pixel coordinates.
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            draw(ctx)
        }
        return pixels
    }

    private static func drawString(_ text: String, at point: CGPoint, font: CTFont, color: CGColor, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attributed)
        ctx.saveGState()
        // Unflip locally for CoreText baseline.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = point
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func slice(
        _ full: [UInt32], fullWidth: Int, fullHeight: Int,
        offsetX: Int, viewWidth: Int,
        overlay: ((inout [UInt32], Int, Int, Int) -> Void)? = nil
    ) -> [UInt32] {
        var view = [UInt32](repeating: white, count: viewWidth * fullHeight)
        for y in 0..<fullHeight {
            let src = y * fullWidth + offsetX
            let dst = y * viewWidth
            for x in 0..<viewWidth {
                view[dst + x] = full[src + x]
            }
        }
        overlay?(&view, viewWidth, fullHeight, offsetX)
        return view
    }

    private static func pixels(of image: CGImage) -> [UInt32] {
        ScrollStitcherTests.pixels(of: image)
    }

    /// Counts columns that differ from `expected` (outside optional skipped row ranges).
    private static func differingColumns(
        _ actual: [UInt32], _ expected: [UInt32], width: Int, height: Int,
        skippingRows: [Range<Int>] = []
    ) -> [Int] {
        guard actual.count == expected.count else { return [-1] }
        return (0..<width).filter { x in
            (0..<height).contains { y in
                if skippingRows.contains(where: { $0.contains(y) }) { return false }
                return actual[y * width + x] != expected[y * width + x]
            }
        }
    }

    // MARK: 1. Real horizontal text (English + Chinese) with fixed top toolbar & bottom status bar

    @Test func horizontalTextWithFixedTopHeaderAndBottomBar() throws {
        let fullWidth = 2600, height = 560, viewWidth = 640
        let topBar = 88, bottomBar = 44
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.12, 0.14, 0.18, 1])!
        let headerInk = CGColor(colorSpace: Self.space, components: [0.95, 0.97, 1.0, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            let gridColor = CGColor(colorSpace: Self.space, components: [0.88, 0.90, 0.93, 1])!
            let zebraColor = CGColor(colorSpace: Self.space, components: [0.97, 0.98, 0.99, 1])!
            for row in 0..<13 {
                let y = topBar + 10 + row * 32
                if row % 2 == 1 {
                    ctx.setFillColor(zebraColor)
                    ctx.fill(CGRect(x: 0, y: y - 4, width: fullWidth, height: 32))
                }
                ctx.setFillColor(gridColor)
                ctx.fill(CGRect(x: 0, y: y + 27, width: fullWidth, height: 1))
                let text = "Row \(row + 1) | 订单编号 ORD-2026-\(1000 + row * 37) | Customer Alpha-\(row) | Status: Shipped | Region East-Asia-\(row % 5) | Amount $\(1234 + row * 89).50 | Warehouse Tokyo-Bay-\(row) | Tracking TRK\(90000 + row * 113) | Notes: Express delivery confirmed for batch #\(row + 10)"
                Self.drawString(text, at: CGPoint(x: 16, y: y + 18), font: font, color: ink, in: ctx)
            }
        }

        // Fixed top bar + fixed bottom bar drawn onto every frame.
        let topChrome = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF28_3040) { ctx in
            Self.drawString("Workspace  ›  Orders Table  ›  Q4 Report", at: CGPoint(x: 20, y: 34), font: font, color: headerInk, in: ctx)
            Self.drawString("Filter   Sort   Group   Export   Share", at: CGPoint(x: 20, y: 68), font: font, color: headerInk, in: ctx)
        }
        let bottomChrome = Self.renderTextCanvas(width: viewWidth, height: bottomBar, background: 0xFFF0_F2F5) { ctx in
            Self.drawString("Ready  •  13 rows  •  UTF-8  •  Ln 1, Col 1", at: CGPoint(x: 16, y: 28), font: font, color: ink, in: ctx)
        }

        func frame(at offsetX: Int) -> [UInt32] {
            Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, h, _ in
                for y in 0..<topBar {
                    for x in 0..<w { view[y * w + x] = topChrome[y * w + x] }
                }
                for y in 0..<bottomBar {
                    let row = h - bottomBar + y
                    for x in 0..<w { view[row * w + x] = bottomChrome[y * w + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        for step in [42, 68, 95, 51, 110, 74, 83, 60, 128, 49, 88, 72] {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
        #expect(picture.height == height)
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width {
                expected[y * picture.width + x] = content[y * fullWidth + x]
            }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height, skippingRows: [0..<topBar, (height - bottomBar)..<height])
        #expect(badCols.isEmpty, "Differing content columns: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 2. Spreadsheet with horizontal gridlines, sparse cells, frozen left column, and top/bottom chrome

    @Test func spreadsheetWithGridlinesSparseCellsAndFrozenLeftColumn() throws {
        let fullWidth = 2800, height = 520, viewWidth = 680
        let frozenLeft = 110, topBar = 56, bottomBar = 32
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.1, 0.12, 1])!

        let sheet = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            let grid = CGColor(colorSpace: Self.space, components: [0.85, 0.87, 0.90, 1])!
            // Horizontal gridlines every 32px.
            for row in 0..<14 {
                let y = topBar + row * 32
                ctx.setFillColor(grid)
                ctx.fill(CGRect(x: 0, y: y, width: fullWidth, height: 1))
            }
            // Vertical column dividers every 140px with sparse short/medium text (many empty cells!).
            let colWidth = 140
            for col in 0..<(fullWidth / colWidth) {
                let x = col * colWidth
                ctx.setFillColor(grid)
                ctx.fill(CGRect(x: x, y: topBar, width: 1, height: height - topBar - bottomBar))
                Self.drawString("COL-\(col + 1)", at: CGPoint(x: x + 12, y: topBar + 20), font: font, color: ink, in: ctx)
                for row in 1..<13 {
                    // Sparse: rows 3, 4, 5 are completely empty across the middle 800px, then have text later!
                    if (3...5).contains(row), col < 10 { continue }
                    // Mix of narrow digits ("1", "7"), empty cells, and Chinese/English labels.
                    if (row + col) % 3 == 0 { continue }
                    let label: String
                    if (row + col) % 5 == 0 {
                        label = "\(col * 7 + row)"
                    } else if (row + col) % 4 == 0 {
                        label = "项目\(col)-\(row)"
                    } else {
                        label = "v\(col).\(row * 3)"
                    }
                    Self.drawString(label, at: CGPoint(x: x + 10, y: topBar + row * 32 + 20), font: font, color: ink, in: ctx)
                }
            }
        }

        let leftChrome = Self.renderTextCanvas(width: frozenLeft, height: height, background: 0xFFF3_F4F6) { ctx in
            let grid = CGColor(colorSpace: Self.space, components: [0.80, 0.82, 0.86, 1])!
            ctx.setFillColor(grid)
            ctx.fill(CGRect(x: frozenLeft - 1, y: 0, width: 1, height: height))
            for row in 0..<14 {
                let y = topBar + row * 32
                ctx.setFillColor(grid)
                ctx.fill(CGRect(x: 0, y: y, width: frozenLeft, height: 1))
                Self.drawString(row == 0 ? "Metric" : "Row #\(row)", at: CGPoint(x: 12, y: y + 20), font: font, color: ink, in: ctx)
            }
        }

        func frame(at offsetX: Int) -> [UInt32] {
            Self.slice(sheet, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, h, off in
                // Top toolbar fixed
                for y in 0..<topBar {
                    for x in 0..<w { view[y * w + x] = (y == topBar - 1) ? 0xFFD0_D5DD : 0xFFE8_ECF2 }
                }
                // Bottom bar with a moving scrollbar thumb!
                for y in (h - bottomBar)..<h {
                    for x in 0..<w { view[y * w + x] = 0xFFF2_F4F7 }
                }
                let thumbX = frozenLeft + Int(Double(off) / Double(fullWidth - viewWidth) * Double(w - frozenLeft - 120))
                for y in (h - bottomBar + 6)..<(h - bottomBar + 16) {
                    for x in thumbX..<min(w - 8, thumbX + 90) {
                        view[y * w + x] = 0xFF98_A2B3
                    }
                }
                // Frozen left column
                for y in topBar..<(h - bottomBar) {
                    for x in 0..<frozenLeft { view[y * w + x] = leftChrome[y * frozenLeft + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        // Steady scroll steps that traverse the sparse empty rows (12+ frames!) and into later populated cells.
        for step in [55, 62, 48, 70, 58, 65, 52, 74, 60, 68, 54, 72, 64, 58, 66, 70, 50, 62, 78, 64] {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in topBar..<(height - bottomBar) {
            for x in 0..<frozenLeft { expected[y * picture.width + x] = leftChrome[y * frozenLeft + x] }
            for x in frozenLeft..<picture.width { expected[y * picture.width + x] = sheet[y * fullWidth + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height, skippingRows: [0..<topBar, (height - bottomBar)..<height])
        #expect(badCols.isEmpty, "Differing content columns: \(badCols.prefix(16)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 3. Repeating Kanban board (identical column frames, different card text)

    @Test func repeatingKanbanBoardDoesNotSnapToWrongColumnPeriod() throws {
        let colWidth = 220, columns = 12
        let fullWidth = colWidth * columns, height = 500, viewWidth = 660
        let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 14, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.12, 0.14, 0.18, 1])!

        let board = Self.renderTextCanvas(width: fullWidth, height: height, background: 0xFFF4_F5F7) { ctx in
            let colBg = CGColor(colorSpace: Self.space, components: [0.92, 0.93, 0.95, 1])!
            let cardBg = CGColor(colorSpace: Self.space, components: [1, 1, 1, 1])!
            let border = CGColor(colorSpace: Self.space, components: [0.82, 0.84, 0.88, 1])!
            let accent = CGColor(colorSpace: Self.space, components: [0.22, 0.48, 0.92, 1])!

            for col in 0..<columns {
                let x = col * colWidth + 10
                ctx.setFillColor(colBg)
                ctx.fill(CGRect(x: x, y: 12, width: colWidth - 20, height: height - 24))
                ctx.setFillColor(accent)
                ctx.fill(CGRect(x: x + 12, y: 24, width: 10, height: 10))
                Self.drawString("Stage \(col + 1) - 阶段\(col + 1)", at: CGPoint(x: x + 28, y: 34), font: font, color: ink, in: ctx)

                for card in 0..<4 {
                    let cy = 54 + card * 106
                    let rect = CGRect(x: x + 10, y: cy, width: colWidth - 40, height: 92)
                    ctx.setFillColor(cardBg)
                    ctx.fill(rect)
                    ctx.setStrokeColor(border)
                    ctx.setLineWidth(1)
                    ctx.stroke(rect)
                    // Only 1-2 short text lines per card — huge repeating card geometry!
                    Self.drawString("Task #\(col * 10 + card + 1)", at: CGPoint(x: x + 20, y: cy + 26), font: font, color: ink, in: ctx)
                    Self.drawString("Owner: Dev-\((col * 3 + card * 5) % 29)", at: CGPoint(x: x + 20, y: cy + 52), font: font, color: ink, in: ctx)
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(Self.slice(board, fullWidth: fullWidth, fullHeight: height, offsetX: offset, viewWidth: viewWidth), to: stitcher) == .started)
        // Include varied steps, including steps near card width and fractional fractions of card width!
        for step in [45, 75, 110, 180, 95, 215, 60, 140, 220, 85, 130, 70] {
            offset += step
            let result = ScrollStitcherTests.add(Self.slice(board, fullWidth: fullWidth, fullHeight: height, offsetX: offset, viewWidth: viewWidth), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width { expected[y * picture.width + x] = board[y * fullWidth + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height)
        #expect(badCols.isEmpty, "Differing columns: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 4. Short wide strip with fixed top header (single or few bands!)

    @Test func shortWideStripWithFixedTopHeaderLocksHorizontal() throws {
        let fullWidth = 1800, height = 260, viewWidth = 600, topBar = 52
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.1, 0.1, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            for row in 0..<6 {
                let y = topBar + 16 + row * 30
                Self.drawString("line[\(row)]: const value_\(row) = computeHorizontalStitchingPipeline(offset: \(row * 42), delta: \(row + 7), mode: \"wide-table-stream-\(row)\"); // end-\(row)", at: CGPoint(x: 12, y: y + 14), font: font, color: ink, in: ctx)
            }
        }
        let header = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF1E_2430) { ctx in
            Self.drawString("Editor.swift  •  Modified", at: CGPoint(x: 16, y: 32), font: font, color: CGColor(colorSpace: Self.space, components: [1, 1, 1, 1])!, in: ctx)
        }

        func frame(at offsetX: Int) -> [UInt32] {
            Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, _, _ in
                for y in 0..<topBar {
                    for x in 0..<w { view[y * w + x] = header[y * w + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        for step in [50, 80, 65, 90, 75, 110, 60] {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
    }

    // MARK: 5. Subpixel / slight horizontal antialiasing drift during smooth trackpad scrolling

    @Test func horizontalTextWithSubpixelAntialiasingJitterStitchesAccurately() throws {
        let height = 420, viewWidth = 600
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 16, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.12, 0.16, 1])!

        // Render each frame directly at fractional/jittered X position (simulating Chromium/WebKit/macOS subpixel
        // glyph rasterization where scrolling horizontally shifts glyph subpixel phase by 0.25–0.49px).
        func renderedFrame(scrollX: Double) -> [UInt32] {
            Self.renderTextCanvas(width: viewWidth, height: height) { ctx in
                ctx.setAllowsFontSubpixelPositioning(true)
                ctx.setShouldSubpixelPositionFonts(true)
                ctx.setAllowsFontSubpixelQuantization(false)
                ctx.translateBy(x: -scrollX, y: 0)
                for row in 0..<12 {
                    let y = 24 + row * 32
                    let text = "Section \(row + 1): 横向滚动截图测试 Horizontal scrolling capture with subpixel antialiasing and fine glyph edges — item #\(100 + row * 19), checksum 0x\(String(0xA100 + row * 0x137, radix: 16)), detail value \(row * 314159)"
                    Self.drawString(text, at: CGPoint(x: 16, y: y), font: font, color: ink, in: ctx)
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var scrollX = 0.0
        #expect(ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher) == .started)
        var totalAcceptedOffset = 0
        var lostCount = 0
        // Smooth trackpad-like fractional steps!
        for delta in [37.3, 52.4, 41.6, 68.2, 49.5, 63.3, 55.7, 44.2, 71.8, 39.0] {
            scrollX += delta
            let step = ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher)
            switch step {
            case .scrolled(let off):
                totalAcceptedOffset += off
                // Each step's measured integer offset must be within 1px of true scroll delta!
                #expect(abs(Double(off) - delta) <= 1.5, "True delta \(delta), measured \(off)")
            default:
                lostCount += 1
                Issue.record("Unexpected step \(step) at scrollX=\(scrollX) (delta=\(delta)): \(stitcher.lostBecause)")
            }
        }
        #expect(lostCount == 0)
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        let expectedWidth = Int(scrollX.rounded()) + viewWidth
        #expect(abs(picture.width - expectedWidth) <= 4, "width \(picture.width) vs expected ~\(expectedWidth); \(stitcher.summary)")
    }

    // MARK: 6. Right -> Left -> Right back-and-forth with leading whitespace/gridlines (tests keepHead overlap bug!)

    @Test func horizontalBackAndForthNeverDuplicatesHeadOrTail() throws {
        let fullWidth = 2000, height = 360, viewWidth = 500
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.1, 0.12, 1])!

        // Leading 110px has only horizontal gridlines (agreement == 3!), followed by unique text.
        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            let grid = CGColor(colorSpace: Self.space, components: [0.86, 0.88, 0.90, 1])!
            for row in 0..<10 {
                let y = 20 + row * 32
                ctx.setFillColor(grid)
                ctx.fill(CGRect(x: 0, y: y + 18, width: fullWidth, height: 1))
                Self.drawString("LeftPadRow\(row) — Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho Sigma", at: CGPoint(x: 110, y: y + 12), font: font, color: ink, in: ctx)
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 20
        #expect(ScrollStitcherTests.add(Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offset, viewWidth: viewWidth), to: stitcher) == .started)
        for step in [60, 80, -100, -60, 120, 100, -80, 140] {
            offset += step
            let result = ScrollStitcherTests.add(Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offset, viewWidth: viewWidth), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        let picture = try #require(stitcher.picture())
        let minOffset = 0, maxOffset = offset
        #expect(picture.width == maxOffset + viewWidth - minOffset, "width \(picture.width) vs \(maxOffset + viewWidth - minOffset); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width { expected[y * picture.width + x] = content[y * fullWidth + minOffset + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height)
        #expect(badCols.isEmpty, "Differing columns: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 7. Relocation after fast horizontal jump updates tail cleanly without duplicating trailing columns

    @Test func horizontalRelocationAfterFastScrollNeverDuplicatesTail() throws {
        let fullWidth = 2400, height = 360, viewWidth = 500
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.1, 0.12, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            let grid = CGColor(colorSpace: Self.space, components: [0.86, 0.88, 0.90, 1])!
            for row in 0..<10 {
                let y = 20 + row * 32
                ctx.setFillColor(grid)
                ctx.fill(CGRect(x: 0, y: y + 18, width: fullWidth, height: 1))
                Self.drawString("ColA-\(row)  ColB-\(row)  ColC-\(row)  ColD-\(row)  ColE-\(row)  ColF-\(row)  ColG-\(row)  ColH-\(row)  ColI-\(row)  ColJ-\(row)  ColK-\(row)", at: CGPoint(x: 16, y: y + 12), font: font, color: ink, in: ctx)
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        // Start, scroll right steadily, then scroll back, then jump forward past previous reference to trigger relocate().
        var offset = 0
        #expect(ScrollStitcherTests.add(Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offset, viewWidth: viewWidth), to: stitcher) == .started)
        for step in [80, 80, 80, 80, 80] {
            offset += step
            #expect(ScrollStitcherTests.add(Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offset, viewWidth: viewWidth), to: stitcher) == .scrolled(offset: step))
        }
        // Jump back to 100 (relocates inside canvas), then jump forward to 500 (relocates AND extends past previous end!).
        #expect(ScrollStitcherTests.add(Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: 100, viewWidth: viewWidth), to: stitcher) == .scrolled(offset: -300))
        #expect(ScrollStitcherTests.add(Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: 500, viewWidth: viewWidth), to: stitcher) == .scrolled(offset: 400))

        let picture = try #require(stitcher.picture())
        #expect(picture.width == 500 + viewWidth, "width \(picture.width) vs \(500 + viewWidth); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width { expected[y * picture.width + x] = content[y * fullWidth + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height)
        #expect(badCols.isEmpty, "Differing columns: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 8. Full-width top toolbar + bottom status bar (icons/text across entire width) in compact height

    @Test func fullWidthTopToolbarAndBottomStatusBarLocksHorizontal() throws {
        let fullWidth = 2200, height = 400, viewWidth = 640
        let topBar = 84, bottomBar = 44
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 14, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.12, 0.14, 0.18, 1])!
        let lightInk = CGColor(colorSpace: Self.space, components: [0.95, 0.97, 1.0, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            for row in 0..<8 {
                let y = topBar + 16 + row * 32
                let text = "Item[\(row)] | 水平滚动测试内容 | Endpoint /api/v2/records/\(1000 + row * 23) | latency=\(12 + row * 7)ms | region=us-west-\(row) | payload={status:ok,seq:\(row * 97)} | owner=team-\(row)"
                Self.drawString(text, at: CGPoint(x: 16, y: y + 14), font: font, color: ink, in: ctx)
            }
        }
        // Dense full-width chrome across the entire top and bottom bars so every column has non-flat fixed pixels!
        let topChrome = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF22_2834) { ctx in
            Self.drawString("Tab 1  |  Tab 2  |  Tab 3  |  Dashboard  |  Settings  |  Notifications  |  Account  |  Help", at: CGPoint(x: 10, y: 28), font: font, color: lightInk, in: ctx)
            Self.drawString("Back  Forward  Reload  |  https://app.example.com/workspace/report/2026/q4/metrics  |  Bookmarks  Profile", at: CGPoint(x: 10, y: 64), font: font, color: lightInk, in: ctx)
        }
        let bottomChrome = Self.renderTextCanvas(width: viewWidth, height: bottomBar, background: 0xFFEB_EEF2) { ctx in
            Self.drawString("main*  |  0 Errors  0 Warnings  |  Spaces: 4  |  UTF-8  |  LF  |  Swift 6  |  Ln 42, Col 18  |  100%", at: CGPoint(x: 10, y: 28), font: font, color: ink, in: ctx)
        }

        func frame(at offsetX: Int) -> [UInt32] {
            Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, h, _ in
                for y in 0..<topBar {
                    for x in 0..<w { view[y * w + x] = topChrome[y * w + x] }
                }
                for y in 0..<bottomBar {
                    let row = h - bottomBar + y
                    for x in 0..<w { view[row * w + x] = bottomChrome[y * w + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        for step in [54, 72, 66, 88, 50, 96, 62, 80] {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width { expected[y * picture.width + x] = content[y * fullWidth + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height, skippingRows: [0..<topBar, (height - bottomBar)..<height])
        #expect(badCols.isEmpty, "Differing content columns: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 9. Code editor with short lines idle for 12+ frames between fixed top and bottom bars, then long lines appear

    @Test func codeEditorSparseRowsBetweenTopAndBottomBarsAreNeverErased() throws {
        let fullWidth = 2600, height = 440, viewWidth = 600
        let topBar = 44, bottomBar = 32
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.12, 0.14, 0.18, 1])!
        let lightInk = CGColor(colorSpace: Self.space, components: [0.95, 0.97, 1.0, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            for row in 0..<11 {
                let y = topBar + 12 + row * 30
                // Rows 3..7 are blank from x = 180 to x = 1100 (over 12 scroll frames!), then have content from x = 1150 onward!
                if (3...7).contains(row) {
                    Self.drawString("short_\(row)()", at: CGPoint(x: 16, y: y + 14), font: font, color: ink, in: ctx)
                    Self.drawString("LATE_CONTENT_ROW_\(row)_MUST_NOT_BE_ERASED_BY_STAYS_DETECTION_\(row * 17)", at: CGPoint(x: 1150, y: y + 14), font: font, color: ink, in: ctx)
                } else {
                    let longLine = "func processRow\(row)(input: Buffer\(row), offset: Int, width: Int, height: Int, mode: StitchMode) -> Output\(row) { return stitch(input, seed: \(row * 131), tag: \"horizontal-row-\(row)-end-marker-\(row * 997)\") }"
                    Self.drawString(longLine, at: CGPoint(x: 16, y: y + 14), font: font, color: ink, in: ctx)
                }
            }
        }
        let topChrome = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF20_242C) { ctx in
            Self.drawString("ScrollStitcher.swift  •  StitchLines.swift  •  StitchCanvas.swift  •  Tests.swift", at: CGPoint(x: 12, y: 28), font: font, color: lightInk, in: ctx)
        }
        let bottomChrome = Self.renderTextCanvas(width: viewWidth, height: bottomBar, background: 0xFFEA_EDF2) { ctx in
            Self.drawString("Swift  •  UTF-8  •  LF  •  0 warnings  •  Ready  •  Ln 12, Col 84", at: CGPoint(x: 12, y: 20), font: font, color: ink, in: ctx)
        }

        func frame(at offsetX: Int) -> [UInt32] {
            Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, h, _ in
                for y in 0..<topBar {
                    for x in 0..<w { view[y * w + x] = topChrome[y * w + x] }
                }
                for y in 0..<bottomBar {
                    let row = h - bottomBar + y
                    for x in 0..<w { view[row * w + x] = bottomChrome[y * w + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        for step in Array(repeating: 70, count: 22) {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width { expected[y * picture.width + x] = content[y * fullWidth + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height, skippingRows: [0..<topBar, (height - bottomBar)..<height])
        #expect(badCols.isEmpty, "Differing content columns (erased late rows!): \(badCols.prefix(16)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 10. Subpixel horizontal text combined with fixed top bar AND frozen left column

    @Test func subpixelHorizontalScrollWithFixedTopBarAndFrozenLeftColumn() throws {
        let height = 420, viewWidth = 620, topBar = 64, frozenLeft = 96
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.12, 0.16, 1])!
        let lightInk = CGColor(colorSpace: Self.space, components: [0.96, 0.98, 1.0, 1])!

        let topChrome = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF23_2936) { ctx in
            Self.drawString("Metrics  |  Sales  |  Inventory  |  Forecast  |  Export  |  Share  |  Settings", at: CGPoint(x: 12, y: 40), font: font, color: lightInk, in: ctx)
        }
        let leftChrome = Self.renderTextCanvas(width: frozenLeft, height: height, background: 0xFFF3_F5F8) { ctx in
            for row in 0..<10 {
                Self.drawString("Row \(row + 1)", at: CGPoint(x: 14, y: topBar + 24 + row * 34), font: font, color: ink, in: ctx)
            }
        }

        func renderedFrame(scrollX: Double) -> [UInt32] {
            var pixels = Self.renderTextCanvas(width: viewWidth, height: height) { ctx in
                ctx.setAllowsFontSubpixelPositioning(true)
                ctx.setShouldSubpixelPositionFonts(true)
                ctx.setAllowsFontSubpixelQuantization(false)
                ctx.translateBy(x: Double(frozenLeft) - scrollX, y: 0)
                for row in 0..<10 {
                    let y = topBar + 24 + row * 34
                    let text = "SKU-\(100 + row * 11)  |  产品名称-\(row)  |  Q1: $\(410 + row * 29)  |  Q2: $\(520 + row * 31)  |  Q3: $\(630 + row * 17)  |  Q4: $\(740 + row * 43)  |  YTD Total: $\(2300 + row * 120)"
                    Self.drawString(text, at: CGPoint(x: 12, y: y), font: font, color: ink, in: ctx)
                }
            }
            for y in 0..<height {
                for x in 0..<frozenLeft { pixels[y * viewWidth + x] = leftChrome[y * frozenLeft + x] }
            }
            for y in 0..<topBar {
                for x in 0..<viewWidth { pixels[y * viewWidth + x] = topChrome[y * viewWidth + x] }
            }
            return pixels
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var scrollX = 0.0
        #expect(ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher) == .started)
        for delta in [38.4, 47.3, 55.6, 42.7, 61.2, 48.8, 53.5, 44.5] {
            scrollX += delta
            let step = ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher)
            switch step {
            case .scrolled(let off):
                #expect(abs(Double(off) - delta) <= 1.5, "True delta \(delta), measured \(off)")
            default:
                Issue.record("Unexpected step \(step) at scrollX=\(scrollX) (delta=\(delta)): \(stitcher.lostBecause)")
            }
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        let expectedWidth = Int(scrollX.rounded()) + viewWidth
        #expect(abs(picture.width - expectedWidth) <= 5, "width \(picture.width) vs ~\(expectedWidth); \(stitcher.summary)")
    }

    // MARK: 11. Smooth slow fractional trackpad scrolling (40+ small steps) never compresses or stretches text

    @Test func smoothSlowFractionalTrackpadScrollingNeverCompressesOrStretchesText() throws {
        let height = 380, viewWidth = 600
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.12, 0.16, 1])!

        func renderedFrame(scrollX: Double) -> [UInt32] {
            Self.renderTextCanvas(width: viewWidth, height: height) { ctx in
                ctx.setAllowsFontSubpixelPositioning(true)
                ctx.setShouldSubpixelPositionFonts(true)
                ctx.setAllowsFontSubpixelQuantization(false)
                ctx.translateBy(x: -scrollX, y: 0)
                for row in 0..<10 {
                    let y = 24 + row * 34
                    let text = "TrackpadRow[\(row)] — Smooth horizontal scrolling without text squashing or drift — Segment \(row * 13 + 7) — Alpha Beta Gamma Delta Epsilon Zeta Eta Theta"
                    Self.drawString(text, at: CGPoint(x: 16, y: y), font: font, color: ink, in: ctx)
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var scrollX = 0.0
        #expect(ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher) == .started)
        var maxScrollX = 0.0
        // 35 small fractional forward ticks (+5.3 px/frame), then 8 small reverse ticks (-5.3), then 25 forward (+6.7)
        let deltas = Array(repeating: 5.3, count: 35) + Array(repeating: -5.3, count: 8) + Array(repeating: 6.7, count: 25)
        for delta in deltas {
            scrollX += delta
            maxScrollX = max(maxScrollX, scrollX)
            let step = ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher)
            #expect(step != .lost, "Lost tracking at scrollX=\(scrollX) (delta=\(delta)): \(stitcher.lostBecause)")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        let expectedWidth = Int(maxScrollX.rounded()) + viewWidth
        // Without subpixel drift accumulation & coalescing, 60 fractional steps accumulate 15-30px of text compression/stretch.
        #expect(abs(picture.width - expectedWidth) <= 3, "Cumulative drift! width \(picture.width) vs expected \(expectedWidth); \(stitcher.summary)")
    }

    // MARK: 12. Subpixel horizontal text with repeating solid badges/dividers must not false-lock on repeating period

    @Test func subpixelHorizontalTextWithRepeatingBadgesDoesNotFalseLockOnPeriod() throws {
        let height = 400, viewWidth = 640, cardPeriod = 180
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 14, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.12, 0.16, 1])!
        let divider = CGColor(colorSpace: Self.space, components: [0.80, 0.82, 0.86, 1])!
        let badgeColors: [CGColor] = [
            CGColor(colorSpace: Self.space, components: [0.22, 0.48, 0.88, 1])!,
            CGColor(colorSpace: Self.space, components: [0.16, 0.65, 0.42, 1])!,
        ]

        func renderedFrame(scrollX: Double) -> [UInt32] {
            Self.renderTextCanvas(width: viewWidth, height: height) { ctx in
                ctx.setAllowsFontSubpixelPositioning(true)
                ctx.setShouldSubpixelPositionFonts(true)
                ctx.setAllowsFontSubpixelQuantization(false)
                // Draw repeating integer-snapped solid cards/badges every 180px PLUS subpixel-positioned unique text!
                for card in 0..<12 {
                    let cardX = Double(card * cardPeriod) - scrollX
                    guard cardX + Double(cardPeriod) > 0, cardX < Double(viewWidth) else { continue }
                    let snappedX = cardX.rounded()
                    // Solid 14px vertical accent bar + solid 10px pill blocks identical on every card (exact hash trap!)
                    ctx.setFillColor(divider)
                    ctx.fill(CGRect(x: snappedX, y: 12, width: 4, height: Double(height - 24)))
                    ctx.setFillColor(badgeColors[card % 2])
                    for row in 0..<8 {
                        let y = Double(24 + row * 44)
                        ctx.fill(CGRect(x: snappedX + 10, y: y, width: 14, height: 14))
                    }
                    // Unique text rendered at true fractional X (breaks exact CRC32 hashes on text columns!)
                    for row in 0..<8 {
                        let y = Double(26 + row * 44)
                        Self.drawString("Card#\(card)-R\(row) v\(card * 19 + row * 7)", at: CGPoint(x: cardX + 30, y: y + 10), font: font, color: ink, in: ctx)
                    }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var scrollX = 0.0
        #expect(ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher) == .started)
        for delta in [37.4, 43.3, 51.6, 29.7, 62.2, 48.5, 39.3] {
            scrollX += delta
            let step = ScrollStitcherTests.add(renderedFrame(scrollX: scrollX), to: stitcher)
            switch step {
            case .scrolled(let off):
                #expect(abs(Double(off) - delta) <= 2.0, "False-locked! True delta \(delta), measured \(off)")
            default:
                Issue.record("Unexpected step \(step) at scrollX=\(scrollX) (delta=\(delta)): \(stitcher.lostBecause)")
            }
        }
        let picture = try #require(stitcher.picture())
        let expectedWidth = Int(scrollX.rounded()) + viewWidth
        #expect(abs(picture.width - expectedWidth) <= 5, "width \(picture.width) vs \(expectedWidth); \(stitcher.summary)")
    }

    // MARK: 13. Dual frozen sidebars (left nav + right inspector) + fixed top toolbar with horizontal canvas between

    @Test func dualFrozenSidebarsAndTopToolbarStitchMiddleCanvasCleanly() throws {
        let fullWidth = 2200, height = 420, viewWidth = 760
        let topBar = 52, leftSidebar = 130, rightInspector = 130
        let canvasViewWidth = viewWidth - leftSidebar - rightInspector
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 14, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.12, 0.14, 0.18, 1])!
        let lightInk = CGColor(colorSpace: Self.space, components: [0.95, 0.97, 1.0, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            for row in 0..<9 {
                let y = topBar + 18 + row * 38
                let text = "TimelineTrack\(row) | Clip-\(row)A [00:00-00:15] | Clip-\(row)B [00:15-00:32] | Clip-\(row)C [00:32-00:58] | Clip-\(row)D [00:58-01:24] | Clip-\(row)E [01:24-02:00]"
                Self.drawString(text, at: CGPoint(x: 12, y: y + 12), font: font, color: ink, in: ctx)
            }
        }
        let topChrome = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF1E_222B) { ctx in
            Self.drawString("File   Edit   View   Timeline   Export   |   Project: HorizontalDemo", at: CGPoint(x: 16, y: 32), font: font, color: lightInk, in: ctx)
        }
        let leftChrome = Self.renderTextCanvas(width: leftSidebar, height: height, background: 0xFFF2_F4F7) { ctx in
            for row in 0..<9 {
                Self.drawString("Layer \(row + 1)", at: CGPoint(x: 16, y: topBar + 30 + row * 38), font: font, color: ink, in: ctx)
            }
        }
        let rightChrome = Self.renderTextCanvas(width: rightInspector, height: height, background: 0xFFF2_F4F7) { ctx in
            for row in 0..<9 {
                Self.drawString("Prop \(row + 1): 100%", at: CGPoint(x: 12, y: topBar + 30 + row * 38), font: font, color: ink, in: ctx)
            }
        }

        func frame(at offsetX: Int) -> [UInt32] {
            var view = [UInt32](repeating: Self.white, count: viewWidth * height)
            for y in 0..<height {
                for x in 0..<leftSidebar { view[y * viewWidth + x] = leftChrome[y * leftSidebar + x] }
                for x in 0..<canvasViewWidth {
                    view[y * viewWidth + leftSidebar + x] = content[y * fullWidth + offsetX + x]
                }
                for x in 0..<rightInspector {
                    view[y * viewWidth + leftSidebar + canvasViewWidth + x] = rightChrome[y * rightInspector + x]
                }
            }
            for y in 0..<topBar {
                for x in 0..<viewWidth { view[y * viewWidth + x] = topChrome[y * viewWidth + x] }
            }
            return view
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        for step in [64, 72, 80, 56, 92, 68, 76] {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth, "width \(picture.width) vs \(offset + viewWidth); \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<leftSidebar { expected[y * picture.width + x] = leftChrome[y * leftSidebar + x] }
            for x in 0..<(offset + canvasViewWidth) {
                expected[y * picture.width + leftSidebar + x] = content[y * fullWidth + x]
            }
            for x in 0..<rightInspector {
                expected[y * picture.width + leftSidebar + offset + canvasViewWidth + x] = rightChrome[y * rightInspector + x]
            }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height, skippingRows: [0..<topBar])
        #expect(badCols.isEmpty, "Differing columns with dual sidebars: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }

    // MARK: 14. Preferred horizontal axis succeeds even when fixed top + bottom chrome exceeds 50% of viewport height

    @Test func preferredHorizontalAxisWorksEvenWithTallChrome() throws {
        let fullWidth = 2000, height = 400, viewWidth = 600
        let topBar = 140, bottomBar = 100 // 240px / 400px = 60% chrome, only 40% scrolling strip!
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.12, 0.16, 1])!
        let lightInk = CGColor(colorSpace: Self.space, components: [0.95, 0.97, 1.0, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            for row in 0..<4 {
                let y = topBar + 16 + row * 36
                Self.drawString("StripRow\(row) | Col1=\(row * 11) | Col2=\(row * 23) | Col3=\(row * 37) | Col4=\(row * 53) | Col5=\(row * 71) | Col6=\(row * 89) | Col7=\(row * 101)", at: CGPoint(x: 16, y: y + 14), font: font, color: ink, in: ctx)
            }
        }
        let topChrome = Self.renderTextCanvas(width: viewWidth, height: topBar, background: 0xFF22_2834) { ctx in
            for r in 0..<4 {
                Self.drawString("Header Line \(r) — Navigation — Controls — Summary — Filters — Actions", at: CGPoint(x: 14, y: 24 + r * 30), font: font, color: lightInk, in: ctx)
            }
        }
        let bottomChrome = Self.renderTextCanvas(width: viewWidth, height: bottomBar, background: 0xFFE9_ECEF) { ctx in
            for r in 0..<3 {
                Self.drawString("Footer Panel \(r) — Diagnostics — Logs — Terminal — Output — Problems", at: CGPoint(x: 14, y: 24 + r * 28), font: font, color: ink, in: ctx)
            }
        }

        func frame(at offsetX: Int) -> [UInt32] {
            Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, h, _ in
                for y in 0..<topBar {
                    for x in 0..<w { view[y * w + x] = topChrome[y * w + x] }
                }
                for y in 0..<bottomBar {
                    let row = h - bottomBar + y
                    for x in 0..<w { view[row * w + x] = bottomChrome[y * w + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        stitcher.preferredAxis = .horizontal
        var offset = 0
        #expect(ScrollStitcherTests.add(frame(at: offset), to: stitcher) == .started)
        for step in [60, 80, 70, 90, 65] {
            offset += step
            let result = ScrollStitcherTests.add(frame(at: offset), to: stitcher)
            #expect(result == .scrolled(offset: step), "offset \(offset) step \(step): got \(result) (\(stitcher.lostBecause))")
        }
        #expect(stitcher.axis == .horizontal)
        let picture = try #require(stitcher.picture())
        #expect(picture.width == offset + viewWidth)
    }

    // MARK: 15. Shrinking leading head after moving right and back never overlaps or duplicates columns

    @Test func shrinkingLeadingHeadNeverOverlapsContent() throws {
        let fullWidth = 1800, height = 320, viewWidth = 500
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, 15, nil)
        let ink = CGColor(colorSpace: Self.space, components: [0.1, 0.12, 0.16, 1])!

        let content = Self.renderTextCanvas(width: fullWidth, height: height) { ctx in
            for row in 0..<8 {
                let y = 24 + row * 36
                Self.drawString("HeadTestRow\(row) | 000 | 111 | 222 | 333 | 444 | 555 | 666 | 777 | 888 | 999 | AAA | BBB | CCC | DDD | EEE", at: CGPoint(x: 12, y: y + 10), font: font, color: ink, in: ctx)
            }
        }
        let banner = Self.renderTextCanvas(width: 140, height: height, background: 0xFFEA_EEF4) { ctx in
            for row in 0..<8 {
                Self.drawString("LeftBar \(row)", at: CGPoint(x: 14, y: 34 + row * 36), font: font, color: ink, in: ctx)
            }
        }

        // Frame 0 & 1 have a 140px left overlay bar; frame 2 collapses it to 40px while scrolled right by +30!
        // This forces keepHead with position (30) > headPosition (0) and new head (40) < old head (140) while
        // position + 40 = 70 <= before.lowerBound (140).
        func frame(at offsetX: Int, barWidth: Int) -> [UInt32] {
            Self.slice(content, fullWidth: fullWidth, fullHeight: height, offsetX: offsetX, viewWidth: viewWidth) { view, w, h, _ in
                for y in 0..<h {
                    for x in 0..<barWidth { view[y * w + x] = banner[y * 140 + x] }
                }
            }
        }

        let stitcher = ScrollStitcher(width: viewWidth, height: height, pixelsPerPoint: 2, colorSpace: Self.space)
        #expect(ScrollStitcherTests.add(frame(at: 0, barWidth: 140), to: stitcher) == .started)
        // Frame 1: head=140 at headPosition=0, canvas=140..<540.
        #expect(ScrollStitcherTests.add(frame(at: 40, barWidth: 140), to: stitcher) == .scrolled(offset: 40))
        // Frame 2: bar disappears while stepping right (+20) -> old[140..<500] aligns at new[120..<480], band=120..<500.
        #expect(ScrollStitcherTests.add(frame(at: 60, barWidth: 0), to: stitcher) == .scrolled(offset: 20))
        // Frame 3: step left (-40) to position=20 -> band=120..<500, position+120=140 <= before.lowerBound(140),
        // triggering keepHead(lines: 0..<120) with position(20) > headPosition(0) and 120 < old head.lines(140)!
        #expect(ScrollStitcherTests.add(frame(at: 20, barWidth: 0), to: stitcher) == .scrolled(offset: -40))
        #expect(ScrollStitcherTests.add(frame(at: 100, barWidth: 0), to: stitcher) == .scrolled(offset: 80))

        let picture = try #require(stitcher.picture())
        // Expected width: new head (120) + content 140..<600 (460) = 580!
        // Without the keepHead fix, old head lines 120..<140 were also recovered at 120..<140 -> width 600 (20px overlap).
        #expect(picture.width == 580, "Overlap in keepHead! width \(picture.width) vs 580; \(stitcher.summary)")
        var expected = [UInt32](repeating: Self.white, count: picture.width * height)
        for y in 0..<height {
            for x in 0..<picture.width { expected[y * picture.width + x] = content[y * fullWidth + 20 + x] }
        }
        let badCols = Self.differingColumns(Self.pixels(of: picture), expected, width: picture.width, height: height)
        #expect(badCols.isEmpty, "Corrupted columns after keepHead: \(badCols.prefix(12)) of \(badCols.count); \(stitcher.summary)")
    }
}
