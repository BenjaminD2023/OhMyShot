import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import OMSStudio

@MainActor
struct StudioRedactionTests {
    typealias Mask = StudioProject.RedactionMask
    private let size = CGSize(width: 160, height: 100)
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    private func document(_ project: StudioProject, folder: URL) -> StudioDocument {
        let document = StudioDocument(source: folder.appending(path: "source.mp4"),
                                      telemetry: .init(width: 160, height: 100, pixelsPerPoint: 1), project: project,
                                      duration: 4, recordingSize: size, folder: folder, hasBeenExported: true, background: { _, _ in nil })
        document.compositionLoader = { _, _ in throw CancellationError() }
        return document
    }

    @Test func masksAndVisibilityRoundTripAndOldProjectsRetainTheirLook() throws {
        let mask = Mask(start: 1, end: 3, rect: CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4),
                        style: .solid, color: .init(red: 1, green: 0.2, blue: 0.3))
        let project = StudioProject(showsCursor: false, redactions: [mask])
        #expect(try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(project)) == project)
        let legacy = try JSONDecoder().decode(StudioProject.self, from: Data("{}".utf8))
        #expect(legacy.showsCursor && legacy.redactions.isEmpty)
    }

    @Test func maskEditsNormalizeAndUndoRedoTogether() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let document = document(StudioProject(), folder: folder)
        defer { document.releasePreview(); try? FileManager.default.removeItem(at: folder) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        document.undoManagerProvider = { undo }
        undo.beginUndoGrouping()
        let id = try #require(document.addRedaction(at: 1))
        undo.endUndoGrouping()
        let original = try #require(document.project.redactions.first)
        #expect(document.selection == .redaction(id) && original.start == 1)
        undo.undo()
        #expect(document.project.redactions.isEmpty && document.selection == .none)
        undo.redo()
        #expect(document.project.redactions == [original])
        var changed = original
        changed.start = -1
        changed.end = 20
        changed.rect = CGRect(x: 0.5, y: -0.5, width: 1, height: 1)
        changed.strength = 2
        changed.style = .pixelate
        undo.beginUndoGrouping()
        document.updateRedaction(changed)
        undo.endUndoGrouping()
        let normalized = try #require(document.project.redactions.first)
        #expect(normalized.start == 0 && normalized.end == 4 && normalized.strength == 1 && normalized.style == .pixelate)
        #expect(normalized.rect == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        undo.undo()
        #expect(document.project.redactions == [original])
        undo.redo()
        document.selection = .redaction(id)
        undo.beginUndoGrouping()
        document.deleteSelection()
        undo.endUndoGrouping()
        #expect(document.project.redactions.isEmpty && document.selection == .none)
        undo.undo()
        #expect(document.project.redactions == [normalized])
        try await document.flushSave()
    }

    @Test func interactiveCutEdgesAndImportedCutsKeepFiftyMilliseconds() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let doc = document(.init(cuts: [1...4]), folder: folder)
        defer { doc.releasePreview(); try? FileManager.default.removeItem(at: folder) }
        let cut = try #require(doc.setCutEdge(at: 1, start: true, to: 0))
        #expect(abs(cut.lowerBound - 0.05) < 1e-9 && cut.upperBound == 4)
        doc.restoreCut(at: cut.lowerBound)
        doc.cut(0...0.5)
        let resized = try #require(doc.resizeCut(at: 0, start: 0, end: 5))
        #expect(resized.lowerBound == 0 && abs(resized.upperBound - 3.95) < 1e-9)
        let segments = StudioComposition.keptSegments(duration: 4, cuts: [-2...1, 1...6])
        #expect(abs(segments.reduce(0) { $0 + $1.duration } - 0.05) < 1e-9)
        #expect(StudioProject.normalizedCuts([0...2], duration: 0.03).isEmpty)
        try await doc.flushSave()
    }

    private func renderer(_ project: StudioProject, telemetry: StudioTelemetry? = nil) -> StudioRenderer {
        StudioRenderer(telemetry: telemetry ?? .init(width: size.width, height: size.height, pixelsPerPoint: 1),
                       project: project, duration: 4, recordingSize: size, background: nil)
    }

    private func pixel(_ image: CIImage, _ x: Double, _ y: Double) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4,
                       bounds: CGRect(x: floor(x), y: floor(y), width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return bytes
    }

    @Test func allThreeStylesOnlyCoverTheirSourcePixelsDuringTheirInterval() throws {
        let mask = Mask(start: 1, end: 2, rect: CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.4), strength: 1)
        var project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, showsCursor: false, redactions: [mask])
        let source = try #require(CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputWidth": 2, "inputSharpness": 1, "inputColor0": CIColor.white, "inputColor1": CIColor.black,
        ])?.outputImage).cropped(to: CGRect(origin: .zero, size: size))
        for style in Mask.Style.allCases {
            project.redactions[0].style = style
            let renderer = renderer(project)
            let hidden = renderer.image(source: source, at: 1)
            let visible = renderer.image(source: source, at: 2)
            let before = (52...76).map { pixel(visible, Double($0), 78)[0] }
            let after = (52...76).map { pixel(hidden, Double($0), 78)[0] }
            #expect(after != before)
            switch style {
            case .solid: #expect(after.allSatisfy { $0 < 2 })
            case .blur: #expect(after.allSatisfy { $0 > 60 && $0 < 220 })
            case .pixelate: #expect(zip(after, after.dropFirst()).filter { $0 != $1 }.count < 6)
            }
            #expect(pixel(hidden, 70, 25) == pixel(visible, 70, 25))
            #expect(pixel(hidden, 20, 78) == pixel(visible, 20, 78))
            #expect(!renderer.isStill(from: 0.99, to: 1) && !renderer.isStill(from: 1.99, to: 2))
        }
    }

    @Test func solidMaskTracksItsPixelsUnderCropZoomAndBackdrop() {
        let mask = Mask(start: 0.25, end: 3, rect: CGRect(x: 0.46, y: 0.39, width: 0.08, height: 0.08))
        let project = StudioProject(background: .blur, padding: 0.1, cornerRadius: 0, shadow: 0,
                                    zooms: [.init(start: 0, end: 3, scale: 2, isAutomatic: false, target: .init(x: 0.5, y: 0.5))],
                                    crop: CGRect(x: 0.1, y: 0.2, width: 0.8, height: 0.6), showsCursor: false, redactions: [mask])
        let renderer = renderer(project)
        let frame = renderer.layout.frame
        let at = 1.4
        #expect(renderer.track.frame(at: at).zoom > 1.9)
        let source = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        let image = renderer.image(source: source, at: at)
        let spot = StudioProject.Zoom.Spot(x: mask.rect.midX, y: mask.rect.midY)
        let visible = renderer.moviePoint(of: spot, in: renderer.view(at: at))
        #expect(frame.contains(visible) && pixel(image, visible.x, visible.y)[0] < 2)
        let outside = renderer.moviePoint(of: .init(x: mask.rect.maxX + 0.03, y: mask.rect.midY), in: renderer.view(at: at))
        #expect(pixel(image, outside.x, outside.y)[0] > 250)
        var all = project
        all.redactions[0].rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        #expect(pixel(self.renderer(all).image(source: source, at: at), 0, 0)[0] < 2)
    }

    @Test func hidingThePointerDoesNotDisableItsZoomTrackOrClicks() {
        let telemetry = StudioTelemetry(width: 1600, height: 1000, pixelsPerPoint: 1,
                                        samples: [.init(time: 0, x: 800, y: 500, cursor: 0)],
                                        clicks: [1.2, 1.4, 1.6].map { .init(time: $0, x: 800, y: 500, button: .primary) })
        var project = StudioProject(padding: 0, cornerRadius: 0, shadow: 0, zooms: AutoZoom.zooms(for: telemetry, duration: 4))
        #expect(!project.zooms.isEmpty)
        project.cursor.style = .highlight
        project.cursor.hidesWhenIdle = false
        project.cursor.showsClicks = false
        let shown = renderer(project, telemetry: telemetry)
        project.showsCursor = false
        let hidden = renderer(project, telemetry: telemetry)
        let source = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        #expect(pixel(shown.image(source: source, at: 1.4), 80, 50)[0] > 0)
        #expect(pixel(hidden.image(source: source, at: 1.4), 80, 50)[0] == 0)
        #expect(shown.track.frame(at: 1.4) == hidden.track.frame(at: 1.4))
        #expect(hidden.track.frame(at: 1.4).zoom > 1 && hidden.track.clickAnchors == shown.track.clickAnchors)
    }

    @Test func timelineAndCanvasGesturesRespectSourceBoundsAndAllowOverlappingMasks() throws {
        let first = Mask(start: 1, end: 2, rect: CGRect(x: 0.1, y: 0.15, width: 0.45, height: 0.3))
        var second = first
        second.id = UUID()
        second.start = 1.5
        #expect(StudioRedactionLane.rows([first, second]).values.sorted() == [0, 1])
        let end = StudioRedactionLane.edited(first, edge: .move, shift: 10, duration: 4)
        #expect(end.start == 3 && end.end == 4)
        #expect(StudioRedactionLane.edited(first, edge: .end, shift: -5, duration: 4).end == 1.05)
        let dragged = StudioRedactionCanvas.edited(first.rect, handle: .body, dx: 2, dy: -1)
        #expect(abs(dragged.maxX - 1) < 1e-9 && dragged.minY == 0 && dragged.size == first.rect.size)
        let resized = StudioRedactionCanvas.edited(first.rect, handle: .bottomLeft, dx: -1, dy: 1)
        #expect(resized.minX == 0 && resized.maxY == 1 && resized.maxX == first.rect.maxX && resized.minY == first.rect.minY)
        let items = StudioTimelineNavigation.items(zooms: [], cuts: [], layouts: [], redactions: [first, second])
        #expect(items.map(\.selection) == [.redaction(first.id), .redaction(second.id)])
    }
}
