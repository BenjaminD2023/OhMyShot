import AppKit
import Foundation
import OMSCore
import Observation

/// One capture being marked up: the document, the tool in hand, what is selected, and every tool's
/// settings. The canvas, the tool rail, and the style capsule all read and change it, and every change
/// to the document goes through here so it can be undone.
@MainActor
@Observable
public final class AnnotationSession {
    public enum Event {
        /// The marks or the canvas changed.
        case document
        case selection
        case tool
        /// A tool's settings, or the selected marks' style, changed.
        case settings
        /// What Undo and Redo would do changed.
        case history
        /// Redaction suggestions came in, or started being looked for.
        case suggestions
        /// The capture's lines of text came in, or started being looked for.
        case textLines
    }

    /// Reads a capture's text for the tools that use it: what the redaction tool suggests covering, and the
    /// lines the highlighter snaps to. Set once by the app, which reads text. Nil leaves the redaction tool
    /// without suggestions and the highlighter drawing freely.
    public static var readText: (@Sendable (CGImage) -> CaptureReading)?

    /// The capture, as it was taken.
    public let base: CGImage
    public private(set) var document: AnnotationDocument
    /// The picture the marks lie on: the capture turned, flipped, and resized as the document says, in the
    /// document's own pixels. `base` itself until the capture is changed that way. Made once for each
    /// turn and size; every reading of pixels by the document's coordinates goes through it. Turning and
    /// resizing make it before they are kept (`apply`), so this makes it only for a document opened that
    /// way or an edit undone or redone; if memory then fails it, the capture stands in.
    public var picture: CGImage {
        let transform = document.transform
        let adjustments = document.adjustments?.normalized
        if let pictureCache, pictureCache.transform == transform, pictureCache.adjustments == adjustments {
            return pictureCache.image
        }
        let image = document.picture(from: base) ?? base
        keepPicture(image, for: transform, adjustments: adjustments)
        return image
    }

    /// Remembers the picture `transform` and `adjustments` make, and lets go of what was read from the one before it.
    private func keepPicture(_ image: CGImage, for transform: CaptureTransform?, adjustments: MediaColorAdjustments?) {
        pictureCache = (transform, adjustments, image)
        edgeCache = nil
        blurCache = nil
        redactionCache = nil
    }

    /// Whether the canvas stays the size it is when pictures are combined or marks drawn past its edges,
    /// which are then cut off, instead of growing to hold them. Kept for the next editor.
    public var locksCanvas: Bool {
        didSet {
            guard locksCanvas != oldValue else { return }
            defaults.set(locksCanvas, forKey: Self.lockCanvasKey)
            notify(.settings)
        }
    }
    /// Whether the canvas never grows whatever the lock says: in place, where it is the part of the screen
    /// chosen.
    @ObservationIgnored public var keepsCanvasFixed = false
    /// Whether the canvas grows to hold what reaches past it (`AnnotationDocument.fittingCanvas`).
    public var growsCanvas: Bool { !locksCanvas && !keepsCanvasFixed }
    /// The shape the crop frame keeps while the crop tool is in hand.
    public private(set) var cropRatio: CropRatio = .free
    /// Whether a single-shot tool (`AnnotationTool.isPutDownAfterMark`) is locked in hand, so `putToolDown()`
    /// keeps it active across consecutive marks. Switching to another tool clears it.
    public var isToolLocked = false {
        didSet {
            guard isToolLocked != oldValue else { return }
            if isToolLocked, !tool.isPutDownAfterMark {
                isToolLocked = false
                return
            }
            if !isChangingTool { notify(.tool) }
        }
    }
    @ObservationIgnored private var isChangingTool = false
    public var tool: AnnotationTool {
        didSet {
            guard tool != oldValue else { return }
            isChangingTool = true
            isToolLocked = false
            isChangingTool = false
            // Cropping and the background are passing modes; the next capture opens with a drawing tool.
            if !tool.isPictureMode, remembersTool, !isPuttingToolDown { defaults.set(tool.rawValue, forKey: Self.toolKey) }
            if tool.isPictureMode, !oldValue.isPictureMode { toolBeforeMode = oldValue }
            if tool == .redact { findRedactionsIfNeeded() }
            if tool == .highlighter { findTextLinesIfNeeded() }
            notify(.tool)
        }
    }
    /// Set while `putToolDown` changes the tool, which the next editor is not to open with.
    @ObservationIgnored private var isPuttingToolDown = false
    /// The tool in hand before cropping or the background, to go back to when done.
    public private(set) var toolBeforeMode: AnnotationTool = .arrow
    /// Whether the tool in hand is the one the next editor opens with. In-place annotation starts with
    /// no tool and keeps its choices to itself.
    @ObservationIgnored private let remembersTool: Bool
    /// The selected marks, in the order they were selected.
    public private(set) var selection: [Annotation.ID] = []
    /// Whether the document changed since it was last kept, or was never kept: an editor on a picture in no file yet.
    public private(set) var hasUnkeptChanges: Bool
    @ObservationIgnored private(set) var keptDocument: AnnotationDocument?
    @ObservationIgnored private(set) var documentRevision: UInt64 = 0
    private final class UndoSnapshot {
        let document: AnnotationDocument
        init(_ document: AnnotationDocument) { self.document = document }
    }
    @ObservationIgnored private let undoSnapshots = NSHashTable<UndoSnapshot>.weakObjects()

    /// Pictures a sweep must keep while this editor is open, including those Undo or Redo could restore.
    public var retainedPictureNames: Set<String> {
        var names = AnnotationProject.pictureNames(of: document)
        if undoManager.canUndo || undoManager.canRedo || undoManager.groupingLevel > 0 {
            for snapshot in undoSnapshots.allObjects { names.formUnion(AnnotationProject.pictureNames(of: snapshot.document)) }
        }
        if let start = liveChangeStart { names.formUnion(AnnotationProject.pictureNames(of: start.document)) }
        if let keptDocument { names.formUnion(AnnotationProject.pictureNames(of: keptDocument)) }
        if case .picture(let name) = lastBackdrop.fill { names.insert(name) }
        return names
    }
    /// What the redaction tool suggests covering, once it has been in hand: under way, in, or failed.
    private var redactionReading = ToolReading<[RedactionSuggestion]>()
    /// The lines of text the highlighter snaps to, once it has been in hand, the same way.
    private var textLineReading = ToolReading<[TextLine]>()
    /// What reading found better covered, once the redaction tool has been in hand.
    public var redactionSuggestions: [RedactionSuggestion] { redactionReading.value ?? [] }
    /// Whether the capture is being read for them.
    public var isFindingRedactions: Bool { redactionReading.status == .finding }
    /// Whether the last reading for them failed, so the capture could not be read: it is read again on
    /// request, or the next time the tool is in hand.
    public var couldNotFindRedactions: Bool { redactionReading.status == .failed }
    /// The capture's lines of text, once the highlighter has been in hand.
    public var textLines: [TextLine] { textLineReading.value ?? [] }
    /// Whether the capture is being read for them.
    public var isFindingTextLines: Bool { textLineReading.status == .finding }
    /// Whether the last reading for them failed, as for the suggestions.
    public var couldNotFindTextLines: Bool { textLineReading.status == .failed }
    /// The capture's text as the tools read it, one reading for both: the part of the picture it looks at,
    /// in the document, and the combined images it saw.
    @ObservationIgnored private var reading: (text: CaptureReading, region: CGRect, images: [Annotation])?
    /// Reads this session's capture in place of `readText`, so tests running side by side each read their
    /// own way.
    @ObservationIgnored var textReader: (@Sendable (CGImage) -> CaptureReading)?

    @ObservationIgnored public let undoManager = UndoManager()
    @ObservationIgnored private let originalScale: CGFloat
    @ObservationIgnored private var nextCounterOverrides: [Counter.Numbering: Int] = [:]
    @ObservationIgnored private var settings: [AnnotationTool: ToolSettings]
    @ObservationIgnored private var listeners: [(Event) -> Void] = []
    @ObservationIgnored private var liveChangeStart: (document: AnnotationDocument, selection: [Annotation.ID])?
    /// The background last set, which the next one starts from.
    @ObservationIgnored public private(set) var lastBackdrop: Backdrop
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pictureCache: (transform: CaptureTransform?, adjustments: MediaColorAdjustments?, image: CGImage)?
    @ObservationIgnored private var edgeCache: (canvas: CGRect, picture: CGImage, edges: EdgeAnalysis)?
    @ObservationIgnored private var blurCache: (canvas: CGRect, picture: CGImage, marks: [Annotation], image: CGImage?)?
    @ObservationIgnored private var redactionCache: (images: [Annotation], picture: CGImage, source: Redactor.Source?)?
    /// How the capture was turned and sized when the readings were made; a different one makes them stale.
    @ObservationIgnored private var readingsTransform: CaptureTransform?

    private static let toolKey = "annotation.tool"
    private static let settingsKey = "annotation.toolSettings"
    private static let backdropKey = "annotation.backdrop"
    private static let watermarkKey = "annotation.watermark"
    private static let lockCanvasKey = "annotation.lockCanvas"

    /// - Parameters:
    ///   - image: the capture.
    ///   - scale: pixels per point of the screen it came from.
    ///   - document: marks made earlier, when a capture is opened again.
    ///   - tool: the tool to start with, which is then not remembered for the editor; nil starts with the
    ///     editor's last tool.
    ///   - defaults: where the editor remembers its tool, tool settings, background, and canvas lock.
    public init(image: CGImage, scale: CGFloat, document: AnnotationDocument? = nil, tool startingTool: AnnotationTool? = nil, defaults: UserDefaults = .standard, isKept: Bool = true) {
        base = image
        self.defaults = defaults
        locksCanvas = defaults.bool(forKey: Self.lockCanvasKey)
        let size = CGSize(width: image.width, height: image.height)
        let initialDocument: AnnotationDocument
        if let document, document.pixelSize == size {
            initialDocument = document
            if let drawn = document.transform?.size, size.width > 0, size.height > 0 {
                let factor = sqrt((drawn.width / size.width) * (drawn.height / size.height))
                originalScale = factor > 0 ? document.scale / factor : document.scale
            } else {
                originalScale = document.scale
            }
        } else {
            let safeScale = scale > 0 ? scale : 1
            initialDocument = AnnotationDocument(pixelSize: size, scale: safeScale)
            originalScale = safeScale
        }
        self.document = initialDocument
        keptDocument = isKept ? initialDocument : nil
        hasUnkeptChanges = !isKept
        remembersTool = startingTool == nil
        let stored = defaults.string(forKey: Self.toolKey).flatMap(AnnotationTool.init(rawValue:))
        tool = startingTool ?? stored.flatMap { $0.isPictureMode ? nil : $0 } ?? .arrow
        settings = Self.loadSettings(from: defaults)
        lastBackdrop = defaults.data(forKey: Self.backdropKey).flatMap { try? JSONDecoder().decode(Backdrop.self, from: $0) } ?? Backdrop()
        undoManager.levelsOfUndo = 100
    }

    /// Calls `handler` after every change, for views that redraw on their own terms.
    public func observe(_ handler: @escaping (Event) -> Void) {
        listeners.append(handler)
    }

    private func notify(_ event: Event) {
        listeners.forEach { $0(event) }
    }

    // MARK: Settings

    /// The distinct tool kinds present in the current selection (empty when nothing is selected).
    public var selectedKinds: Set<AnnotationTool> {
        Set(selectedItems.map(Self.tool(for:)))
    }

    /// Whether the current selection mixes more than one kind of mark.
    public var hasMixedSelection: Bool {
        selectedKinds.count > 1
    }

    /// Whether any selected mark accepts a color (or, with nothing selected, the tool in hand does).
    public var selectionSupportsColor: Bool {
        let items = selectedItems
        guard !items.isEmpty else {
            return switch tool {
            case .spotlight, .magnifier, .crop, .select: false
            case .redact: settings(for: .redact).redaction == .solid
            case .arrow, .line, .rectangle, .ellipse, .pen, .highlighter, .highlightBox, .text, .counter, .background: true
            }
        }
        return items.contains(where: \.supportsColor)
    }

    /// Whether any selected mark accepts a stroke width / counter size.
    public var selectionSupportsLineWidth: Bool {
        selectedItems.contains(where: \.supportsLineWidth)
    }

    /// Whether any selected mark supports a drop shadow.
    public var selectionSupportsShadow: Bool {
        selectedItems.contains(where: \.castsShadow)
    }

    /// The settings the controls show: the selected mark's when one is selected (or, in a mixed
    /// selection, representative values from the marks that support each property), else the tool's.
    public var currentSettings: ToolSettings {
        let items = selectedItems
        if let first = items.first {
            var shown = settings(for: Self.tool(for: first))
            shown.adopt(first)
            if items.count > 1 {
                if !first.supportsColor, let colored = items.first(where: \.supportsColor) {
                    shown.color = colored.style.color
                }
                if !first.supportsLineWidth, let lined = items.first(where: \.supportsLineWidth) {
                    shown.lineWidth = lined.style.lineWidth
                }
                if !first.castsShadow, let shadowed = items.first(where: \.castsShadow) {
                    shown.shadow = shadowed.style.shadow
                }
            }
            return shown
        }
        return settings(for: tool)
    }

    /// The tool whose settings the controls show: the selected mark's kind, or the tool in hand.
    public var currentKind: AnnotationTool {
        if let id = selection.first, let item = document.item(id) { return Self.tool(for: item) }
        return tool
    }

    public func settings(for tool: AnnotationTool) -> ToolSettings {
        settings[tool] ?? .defaults(for: tool)
    }

    /// The value the next placed counter in `numbering` will receive.
    public func nextCounterValue(for numbering: Counter.Numbering) -> Int {
        nextCounterOverrides[numbering] ?? document.nextCounterValue(for: numbering)
    }

    /// Adjusts the next badge number to place for `numbering` (clamped to `>= 1`).
    public func setNextCounterValue(_ value: Int, for numbering: Counter.Numbering) {
        let clamped = max(1, value)
        guard nextCounterOverrides[numbering] != clamped else { return }
        nextCounterOverrides[numbering] = clamped
        notify(.settings)
    }

    /// Advances an active counter-number override after placing a badge with `value`.
    public func didPlaceCounter(value: Int, numbering: Counter.Numbering) {
        if nextCounterOverrides[numbering] != nil {
            nextCounterOverrides[numbering] = value + 1
            notify(.settings)
        }
    }

    /// Changes a setting: on the selected marks (undoably) when there are any, and in every case for
    /// the next marks of their kind. In a mixed selection, each property applies only to the marks that
    /// support it without mangling unrelated properties.
    public func changeSettings(_ actionName: String, _ change: (inout ToolSettings) -> Void) {
        if selection.isEmpty {
            var updated = settings(for: tool)
            let previousDimming = updated.spotlightDimming
            change(&updated)
            settings[tool] = updated
            if tool == .spotlight, updated.spotlightDimming != previousDimming, !document.spots.isEmpty {
                // All spots share one dimming: updating dimming updates existing spots cleanly.
                var document = self.document
                for index in document.items.indices {
                    if case .spotlight(var spot) = document.items[index].shape {
                        spot.dimming = updated.spotlightDimming
                        document.items[index].shape = .spotlight(spot)
                    }
                }
                if isInLiveChange {
                    updateLive(document)
                } else {
                    commit(document, actionName: actionName)
                }
            }
        } else {
            var document = self.document
            var syncedSpotlightDimming: Double?
            let mixed = hasMixedSelection
            for id in selection {
                guard let index = document.index(of: id) else { continue }
                let item = document.items[index]
                let kind = Self.tool(for: item)
                var before = settings(for: kind)
                before.adopt(item)
                var after = before
                change(&after)
                if !mixed {
                    let applied = after.applied(to: item)
                    document.items[index] = applied
                    // The next mark of this kind matches, but keeps its own size where sizes differ by
                    // kind (a text's type size never becomes an arrow's).
                    settings[kind] = after
                    if case .spotlight = item.shape, after.spotlightDimming != before.spotlightDimming {
                        syncedSpotlightDimming = after.spotlightDimming
                    }
                } else {
                    // Mixed selection: apply only supported properties that actually changed.
                    var updatedItem = item
                    var updatedSettings = before
                    var itemChanged = false
                    if after.color != before.color, item.supportsColor {
                        updatedItem.style.color = after.color
                        updatedSettings.color = after.color
                        itemChanged = true
                    }
                    if after.lineWidth != before.lineWidth, item.supportsLineWidth {
                        updatedItem.style.lineWidth = after.lineWidth
                        updatedSettings.lineWidth = after.lineWidth
                        itemChanged = true
                    }
                    if after.shadow != before.shadow, item.castsShadow {
                        updatedItem.style.shadow = after.shadow
                        updatedSettings.shadow = after.shadow
                        itemChanged = true
                    }
                    // Preserve any shape-specific changes if applicable.
                    var shapeApplied = after.applied(to: updatedItem)
                    shapeApplied.style = updatedItem.style
                    if shapeApplied.shape != updatedItem.shape {
                        updatedItem.shape = shapeApplied.shape
                        updatedSettings.adopt(updatedItem)
                        itemChanged = true
                        if case .spotlight(let spot) = updatedItem.shape, after.spotlightDimming != before.spotlightDimming {
                            syncedSpotlightDimming = spot.dimming
                        }
                    }
                    if itemChanged {
                        document.items[index] = updatedItem
                        settings[kind] = updatedSettings
                    }
                }
            }
            if let dimming = syncedSpotlightDimming {
                for index in document.items.indices {
                    if case .spotlight(var spot) = document.items[index].shape {
                        spot.dimming = dimming
                        document.items[index].shape = .spotlight(spot)
                    }
                }
            }
            if isInLiveChange {
                // Restyling text while it is typed is part of that edit's one undo step.
                updateLive(document)
            } else {
                // A thicker line or larger type can reach past the edge.
                commit(fitted(document, holding: selection), actionName: actionName)
            }
        }
        saveSettings()
        notify(.settings)
    }

    /// The tool a mark belongs to, whose settings it shares.
    public static func tool(for item: Annotation) -> AnnotationTool {
        switch item.shape {
        case .arrow: .arrow
        case .line: .line
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .pen: .pen
        case .highlighter, .textHighlight: .highlighter
        case .highlightBox: .highlightBox
        case .text: .text
        case .counter: .counter
        case .redaction: .redact
        case .spotlight: .spotlight
        case .magnifier: .magnifier
        // No tool draws images: they are dropped or pasted in, and selected like anything else.
        case .image: .select
        }
    }

    private static func loadSettings(from defaults: UserDefaults) -> [AnnotationTool: ToolSettings] {
        guard
            let data = defaults.data(forKey: settingsKey),
            let stored = try? JSONDecoder().decode([String: ToolSettings].self, from: data)
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in AnnotationTool(rawValue: key).map { ($0, value) } })
    }

    private func saveSettings() {
        let stored = Dictionary(uniqueKeysWithValues: settings.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.settingsKey)
        }
    }

    /// Leaves cropping or the background for the tool in hand before.
    public func leavePictureMode() {
        if tool.isPictureMode { tool = toolBeforeMode }
    }

    /// Selects `candidate` and locks it in hand when it would otherwise be put down after one mark.
    public func lockTool(_ candidate: AnnotationTool) {
        guard candidate.isPutDownAfterMark else {
            tool = candidate
            return
        }
        if tool != candidate { tool = candidate }
        isToolLocked = true
    }

    /// Puts down a tool that has made its mark (`AnnotationTool.isPutDownAfterMark`): Select takes over, so
    /// the next press adjusts the marks rather than adding another. A tool locked in hand stays active.
    /// The tool stays the one the next editor opens with.
    public func putToolDown() {
        guard tool.isPutDownAfterMark, !isToolLocked else { return }
        isPuttingToolDown = true
        tool = .select
        isPuttingToolDown = false
    }

    /// Puts down any tool in hand, Select taking over, for a mark picked up from the keyboard or by VoiceOver; as
    /// with `putToolDown`, the tool is still the one the next editor opens with.
    public func putToolDownToSelect() {
        guard tool != .select, !tool.isPictureMode else { return }
        isPuttingToolDown = true
        tool = .select
        isPuttingToolDown = false
    }

    // MARK: Background

    /// Sets the background, or takes it away with nil, as one undoable step (or as part of the live
    /// change in progress, such as a slider's drag).
    public func setBackdrop(_ backdrop: Backdrop?, actionName: String) {
        var document = self.document
        document.backdrop = backdrop
        if isInLiveChange {
            // Remembered once the drag ends, not at every step of it.
            updateLive(document)
        } else {
            if let backdrop { rememberBackdrop(backdrop) }
            commit(document, actionName: actionName)
        }
    }

    /// The watermark last set, which a picture without one starts from; its text is what was last typed.
    public var lastWatermark: Watermark {
        defaults.data(forKey: Self.watermarkKey).flatMap { try? JSONDecoder().decode(Watermark.self, from: $0) }
            ?? Watermark(text: NSFullUserName())
    }

    /// Changes the picture's watermark, nil taking it off, as one undoable step (or a step of the live change under
    /// way: a slider dragged, text typed); the watermark set is remembered for the next picture.
    public func changeWatermark(_ actionName: String, _ change: (inout Watermark?) -> Void) {
        var watermark = document.watermark
        change(&watermark)
        guard watermark != document.watermark else { return }
        var document = self.document
        document.watermark = watermark
        if let watermark, let data = try? JSONEncoder().encode(watermark) { defaults.set(data, forKey: Self.watermarkKey) }
        if isInLiveChange { updateLive(document) } else { commit(document, actionName: actionName) }
    }

    /// Changes non-destructive color adjustments and image filters as one undoable step (or a live drag step).
    public func changeAdjustments(_ actionName: String, _ change: (inout MediaColorAdjustments) -> Void) {
        var adjustments = document.adjustments ?? .identity
        change(&adjustments)
        let normalized = adjustments.normalized
        guard normalized != document.adjustments?.normalized else { return }
        var document = self.document
        document.adjustments = normalized
        if isInLiveChange { updateLive(document) } else { commit(document, actionName: actionName) }
    }

    /// Changes the background, starting from the last one set when there is none.
    public func changeBackdrop(_ actionName: String, _ change: (inout Backdrop) -> Void) {
        var backdrop = document.backdrop ?? lastBackdrop
        change(&backdrop)
        setBackdrop(backdrop, actionName: actionName)
    }

    private func rememberBackdrop(_ backdrop: Backdrop) {
        guard backdrop != lastBackdrop else { return }
        lastBackdrop = backdrop
        if let data = try? JSONEncoder().encode(backdrop) {
            defaults.set(data, forKey: Self.backdropKey)
        }
    }

    /// The capture's edge as the canvas keeps it, read once per canvas.
    public var edges: EdgeAnalysis {
        let canvas = document.canvas.standardized
        let picture = self.picture
        if let edgeCache, edgeCache.canvas == canvas, edgeCache.picture === picture { return edgeCache.edges }
        let edges = EdgeAnalysis.of(picture, canvas: canvas)
        edgeCache = (canvas, picture, edges)
        return edges
    }

    /// Where the background, the capture, and its card go; nil without a background.
    public var backdropLayout: BackdropLayout? {
        document.backdrop == nil ? nil : document.backdropLayout(edges: edges)
    }

    /// The blurred capture a blur background shows, with the redactions on it as they are drawn: made once per canvas
    /// and again when a redaction or a combined image (which blurs show) changes, but not at every step of a drag, once
    /// it ends.
    public var blurredCapture: CGImage? {
        let canvas = document.canvas.standardized
        let picture = self.picture
        let marks = document.items.filter {
            switch $0.shape {
            case .redaction, .image: true
            default: false
            }
        }
        if let blurCache, blurCache.canvas == canvas, blurCache.picture === picture, isInLiveChange || blurCache.marks == marks {
            return blurCache.image
        }
        let source = combinedRedactionSource ?? Redactor.Source(base: picture)
        let image = BackdropPainter.blurredCapture(picture, canvas: canvas, redactions: document.redactionCovers(source: source), scale: document.scale)
        blurCache = (canvas, picture, marks, image)
        return image
    }

    // MARK: Images

    /// Combines pictures into the capture, each centered on `point` (pixels) and each later one a
    /// little down and to the right, the canvas grown to hold them unless it is locked, as one undoable
    /// step. `size` is in the document's pixels. The new images are selected.
    public func addImages(_ pictures: [(name: String, size: CGSize)], at point: CGPoint) {
        guard !pictures.isEmpty else { return }
        var document = self.document
        var added: [Annotation.ID] = []
        for (index, picture) in pictures.enumerated() {
            let offset = CGFloat(index) * 24 * document.scale
            let rect = CGRect(
                x: point.x - picture.size.width / 2 + offset, y: point.y - picture.size.height / 2 + offset,
                width: picture.size.width, height: picture.size.height
            ).integral
            let item = Annotation(shape: .image(PlacedImage(rect: rect, name: picture.name)), style: Style(color: .black, lineWidth: 0, shadow: false))
            document.items.append(item)
            added.append(item.id)
        }
        document = fitted(document, holding: added)
        let name = pictures.count == 1 ? String(localized: "Add Image", bundle: .module) : String(localized: "Add Images", bundle: .module)
        commit(document, selecting: added, actionName: name)
    }

    /// Fits the canvas to the marks after `touched` were drawn, moved, or changed: it grows to hold
    /// what reaches past its edge, and shrinks back toward the canvas as set once nothing does
    /// (`AnnotationDocument.fittingCanvas`). Part of the live change in progress, if any. A locked canvas
    /// stays as it is.
    public func fitCanvas(holding touched: [Annotation.ID]) {
        let document = fitted(self.document, holding: touched)
        guard document != self.document else { return }
        if isInLiveChange {
            updateLive(document)
        } else {
            commit(document, actionName: String(localized: "Resize Canvas", bundle: .module))
        }
    }

    /// `document` with its canvas fitted to hold `touched` and what it holds already, unless it is locked.
    func fitted(_ document: AnnotationDocument, holding touched: [Annotation.ID]) -> AnnotationDocument {
        growsCanvas ? document.fittingCanvas(holding: Set(touched)) : document
    }

    /// What blurs and pixelations show: the capture with the images combined into it, and where its
    /// corner is in the document; nil while nothing is combined. Made again only when an image changes.
    public var redactionSource: (image: CGImage, origin: CGPoint)? {
        combinedRedactionSource?.picture
    }

    var combinedRedactionSource: Redactor.Source? {
        let images = document.items.filter { if case .image = $0.shape { true } else { false } }
        let picture = self.picture
        if let redactionCache, redactionCache.images == images, redactionCache.picture === picture { return redactionCache.source }
        let source = AnnotationRenderer.redactionSource(document, base: picture)
        redactionCache = (images, picture, source)
        return source
    }

    // MARK: Reading

    /// What reading looks at: the capture as blurs see it, combined images included, cut to the canvas and
    /// a margin around it, and where its corner is in the document. Annotating a small area of a large
    /// screen in place reads that area, not the whole display; an editor reads the whole capture unless it
    /// is cropped.
    var readingSource: (image: CGImage, origin: CGPoint) {
        let source = redactionSource ?? (picture, .zero)
        let bounds = CGRect(origin: source.origin, size: CGSize(width: source.image.width, height: source.image.height))
        let canvas = document.canvas.standardized
        // Room for a selection moved or grown a little after reading, and for lines its edge cuts.
        let margin = max(max(canvas.width, canvas.height) * 0.25, 160)
        let region = canvas.insetBy(dx: -margin, dy: -margin).integral.intersection(bounds)
        guard !region.isNull, region != bounds, region.width >= 1, region.height >= 1,
              let part = source.image.cropping(to: region.offsetBy(dx: -source.origin.x, dy: -source.origin.y))
        else { return source }
        return (part, region.origin)
    }

    /// The reading of the capture's text the tools share: the one begun for either of them, while the
    /// combined images are as it saw them and it looks at all the canvas shows; else a new one.
    private func sharedReading() -> (text: CaptureReading, origin: CGPoint)? {
        guard let read = textReader ?? Self.readText else { return nil }
        let images = self.images
        let source = redactionSource ?? (picture, .zero)
        let shown = document.canvas.standardized.intersection(
            CGRect(origin: source.origin, size: CGSize(width: source.image.width, height: source.image.height))
        )
        if let reading, reading.images == images, reading.region.contains(shown) {
            return (reading.text, reading.region.origin)
        }
        let part = readingSource
        let text = read(part.image)
        reading = (text, CGRect(origin: part.origin, size: CGSize(width: part.image.width, height: part.image.height)), images)
        return (text, part.origin)
    }

    // MARK: Redaction suggestions

    /// Reads the capture when the redaction tool first needs suggestions. A retry uses the same reading
    /// as the first scan and the highlighter, so a successful language pass needn't run again.
    public func findRedactionsIfNeeded() {
        let retained = redactionReading.value ?? []
        beginReading(\.redactionReading, telling: .suggestions) { text, origin in
            let scan = try await Self.scanRedactions(in: text, origin: origin, retaining: retained)
            return (scan.suggestions, scan.isPartial)
        }
    }

    @concurrent private static func scanRedactions(
        in text: CaptureReading, origin: CGPoint, retaining retained: [RedactionSuggestion]
    ) async throws -> RedactionScanResult {
        var scan = try await text.scanRedactions()
        scan.suggestions = scan.suggestions.map { RedactionSuggestion(rect: $0.rect.offsetBy(dx: origin.x, dy: origin.y), label: $0.label) }
        for prior in retained {
            try Task.checkCancellation()
            if let index = scan.suggestions.firstIndex(where: {
                let shared = $0.rect.intersection(prior.rect)
                let smaller = min($0.rect.width * $0.rect.height, prior.rect.width * prior.rect.height)
                return $0.rect == prior.rect || (!shared.isNull && shared.width * shared.height > smaller * 0.5)
            }) {
                scan.suggestions[index].rect = scan.suggestions[index].rect.union(prior.rect)
            } else {
                scan.suggestions.append(prior)
            }
        }
        return scan
    }

    /// Begins one tool's reading, unless it is under way or in already, from the reading both tools share.
    /// `find` asks that reading for what the tool wants and moves it from the part read into the document
    /// (`origin` is the part's corner there). `event` tells the canvas and the capsule when it begins and
    /// when it ends, found or failed.
    private func beginReading<Value>(
        _ path: ReferenceWritableKeyPath<AnnotationSession, ToolReading<Value>>, telling event: Event,
        _ find: @escaping @MainActor (CaptureReading, CGPoint) async throws -> (value: Value, isPartial: Bool)
    ) {
        guard self[keyPath: path].canBegin, let reading = sharedReading() else { return }
        readingsTransform = document.transform
        let task = Task { [weak self] in
            let found = try? await find(reading.text, reading.origin)
            // A reading dropped midway is no failure.
            guard let self, !Task.isCancelled else { return }
            self[keyPath: path].finish(with: found)
            notify(event)
        }
        self[keyPath: path].begin(task, over: images)
        notify(event)
    }

    /// Drops readings still under way, for a canvas that is closing; the next time their tool is in hand
    /// reads again.
    public func cancelReading() {
        redactionReading.cancel()
        textLineReading.cancel()
    }

    /// The combined images, which reading sees as part of the capture.
    private var images: [Annotation] {
        document.items.filter { if case .image = $0.shape { true } else { false } }
    }

    /// Forgets what was read of a picture whose combined images have changed since, or that was turned,
    /// flipped, resized, or moved/expanded outside the previously read region, and reads it again for the tool in hand.
    private func forgetReadingsOfChangedImages() {
        let images = self.images
        let turned = document.transform != readingsTransform
        let source = redactionSource ?? (picture, .zero)
        let shown = document.canvas.standardized.intersection(
            CGRect(origin: source.origin, size: CGSize(width: source.image.width, height: source.image.height))
        )
        let outOfRegion = reading.map { !shown.isNull && !shown.isEmpty && !$0.region.contains(shown) } ?? false
        if let reading, reading.images != images || turned || outOfRegion { self.reading = nil }
        if let read = redactionReading.readOver, read != images || turned || outOfRegion {
            redactionReading.forget()
            if tool == .redact { findRedactionsIfNeeded() } else { notify(.suggestions) }
        }
        if let read = textLineReading.readOver, read != images || turned || outOfRegion {
            textLineReading.forget()
            if tool == .highlighter { findTextLinesIfNeeded() } else { notify(.textLines) }
        }
    }

    /// The suggestions no redaction covers yet, within what the picture keeps after a crop.
    public var openRedactionSuggestions: [RedactionSuggestion] {
        let covers = document.items.compactMap { item -> CGRect? in
            if case .redaction(let redaction) = item.shape { redaction.rect.standardized } else { nil }
        }
        let kept = document.canvas.standardized
        return redactionSuggestions.filter { suggestion in
            // Only the part a crop keeps needs covering.
            let visible = suggestion.rect.intersection(kept)
            guard !visible.isNull, visible.width > 0, visible.height > 0 else { return false }
            let area = visible.width * visible.height
            return !covers.contains { cover in
                let shared = cover.intersection(visible)
                return !shared.isNull && shared.width * shared.height >= area * 0.9
            }
        }
    }

    /// Where an open suggestion's redaction would go: its covering rectangle, within what a crop keeps.
    public func coveringRect(of suggestion: RedactionSuggestion) -> CGRect {
        suggestion.coveringRect(within: document.canvas)
    }

    /// The open suggestion at `point` (capture pixels), if any.
    public func redactionSuggestion(at point: CGPoint) -> RedactionSuggestion? {
        openRedactionSuggestions.first { coveringRect(of: $0).contains(point) }
    }

    /// Covers the open suggestion at `point` with a redaction in the tool's method, as one undoable step.
    @discardableResult
    public func acceptRedactionSuggestion(at point: CGPoint) -> Bool {
        guard let suggestion = redactionSuggestion(at: point) else { return false }
        return acceptRedactionSuggestion(suggestion)
    }

    /// Covers `suggestion`, if it is still open, as one undoable step.
    @discardableResult
    public func acceptRedactionSuggestion(_ suggestion: RedactionSuggestion) -> Bool {
        guard openRedactionSuggestions.contains(suggestion) else { return false }
        cover([suggestion], actionName: String(localized: "Redact", bundle: .module))
        return true
    }

    /// Covers every open suggestion, as one undoable step.
    public func acceptAllRedactionSuggestions() {
        let open = openRedactionSuggestions
        guard !open.isEmpty else { return }
        cover(open, actionName: String(localized: "Redact All", bundle: .module))
    }

    private func cover(_ suggestions: [RedactionSuggestion], actionName: String) {
        let settings = settings(for: .redact)
        var newDocument = document
        for suggestion in suggestions {
            let rect = coveringRect(of: suggestion)
            if let mark = AnnotationTool.redact.mark(from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), constrained: false, settings: settings) {
                newDocument.items.append(mark)
            }
        }
        commit(newDocument, selecting: [], actionName: actionName)
    }

    // MARK: Text lines

    /// Reads the capture for its lines of text, once per session: the first time the highlighter is in
    /// hand, so nothing is read for an editor that never highlights. The reading is the one the redaction
    /// suggestions come from, so what both need is read once. A stroke drawn before they come in is drawn
    /// freely.
    public func findTextLinesIfNeeded() {
        beginReading(\.textLineReading, telling: .textLines) { text, origin in
            let lines = try await text.textLines().filter { !$0.words.isEmpty }.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
            return (lines, false)
        }
    }

    /// Where the reading for the tool in hand stands: for the redaction tool's suggestions, or the lines of
    /// text the highlighter snaps to. Tools that read nothing have nothing to tell.
    var readingStatusForTool: ReadingStatus { readingStatus(for: tool) }

    func readingStatus(for tool: AnnotationTool) -> ReadingStatus {
        switch tool {
        case .redact: redactionReading.status
        case .highlighter: textLineReading.status
        case .select, .arrow, .line, .rectangle, .ellipse, .pen, .highlightBox, .text, .counter, .spotlight, .magnifier, .crop, .background: .resting
        }
    }

    /// Whether the capture is being read for the tool in hand.
    public var isReadingForTool: Bool { readingStatusForTool == .finding }

    /// Whether the last reading for the tool in hand failed.
    public var readingFailedForTool: Bool { readingStatusForTool == .failed }

    /// Reads the capture again for the tool in hand after a failed or incomplete reading.
    public func retryReadingForTool() { retryReading(for: tool) }

    func retryReading(for tool: AnnotationTool) {
        switch tool {
        case .redact: findRedactionsIfNeeded()
        case .highlighter: findTextLinesIfNeeded()
        case .select, .arrow, .line, .rectangle, .ellipse, .pen, .highlightBox, .text, .counter, .spotlight, .magnifier, .crop, .background: break
        }
    }

    /// Whether a size means anything for what the controls change: not for highlights snapped to text,
    /// whose height is their text's.
    public var sizeApplies: Bool {
        let selected = selectedItems
        return selected.isEmpty || selected.contains { if case .textHighlight = $0.shape { false } else { true } }
    }

    // MARK: Selection

    public func select(_ ids: [Annotation.ID]) {
        let ids = ids.filter { document.item($0) != nil }
        guard ids != selection else { return }
        selection = ids
        notify(.selection)
    }

    public func selectAll() {
        select(document.items.map(\.id))
    }

    public var selectedItems: [Annotation] {
        selection.compactMap { document.item($0) }
    }

    // MARK: Changes

    /// Replaces the document as one undoable step named `actionName`.
    public func commit(_ newDocument: AnnotationDocument, selecting newSelection: [Annotation.ID]? = nil, actionName: String) {
        guard newDocument != document || (newSelection.map { $0 != selection } ?? false) else { return }
        let old = (document, selection)
        set(newDocument, selection: newSelection ?? selection.filter { newDocument.item($0) != nil })
        registerUndo(restoring: old.0, selection: old.1, actionName: actionName)
    }

    /// Starts a change made over several events, such as a drag: updates until `endLiveChange` become
    /// one undo step.
    public func beginLiveChange() {
        liveChangeStart = (document, selection)
    }

    /// Shows the document mid-change, without an undo step.
    public func updateLive(_ newDocument: AnnotationDocument, selecting newSelection: [Annotation.ID]? = nil) {
        set(newDocument, selection: newSelection ?? selection.filter { newDocument.item($0) != nil })
    }

    /// Ends a live change; nothing is recorded when nothing changed.
    public func endLiveChange(actionName: String) {
        guard let start = liveChangeStart else { return }
        liveChangeStart = nil
        guard start.document != document else { return }
        if let backdrop = document.backdrop, backdrop != start.document.backdrop { rememberBackdrop(backdrop) }
        registerUndo(restoring: start.document, selection: start.selection, actionName: actionName)
    }

    /// Abandons a live change, putting the document back as it was.
    public func cancelLiveChange() {
        guard let start = liveChangeStart else { return }
        liveChangeStart = nil
        set(start.document, selection: start.selection)
    }

    /// Ends live-change tracking without reverting the document (e.g., when an inline-edited mark was removed externally).
    public func discardLiveChange() {
        liveChangeStart = nil
    }

    public var isInLiveChange: Bool { liveChangeStart != nil }

    /// Marks the current document as kept: the capture file now shows it.
    public func markKept() {
        markKept(document)
    }

    /// Records what actually reached disk, even if editing continued while it was rendered.
    public func markKept(_ persistedDocument: AnnotationDocument) {
        keptDocument = persistedDocument
        let unkept = document != persistedDocument
        guard unkept != hasUnkeptChanges else { return }
        hasUnkeptChanges = unkept
        notify(.history)
    }

    private func set(_ newDocument: AnnotationDocument, selection newSelection: [Annotation.ID]) {
        let documentChanged = newDocument != document
        let selectionChanged = newSelection != selection
        document = newDocument
        selection = newSelection
        if documentChanged {
            documentRevision &+= 1
            hasUnkeptChanges = keptDocument != newDocument
            notify(.document)
        }
        if selectionChanged { notify(.selection) }
    }

    private func registerUndo(restoring old: AnnotationDocument, selection oldSelection: [Annotation.ID], actionName: String) {
        let snapshot = UndoSnapshot(old)
        undoSnapshots.add(snapshot)
        undoManager.registerUndo(withTarget: self) { session in
            let current = (session.document, session.selection)
            session.set(snapshot.document, selection: oldSelection)
            session.registerUndo(restoring: current.0, selection: current.1, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        // Told here rather than through the undo manager's group notifications, which close only at
        // the end of an event and are not posted for every change.
        notify(.history)
        forgetReadingsOfChangedImages()
    }

    /// Undoes the last change to the marks.
    public func undo() {
        guard undoManager.canUndo else { return }
        undoManager.undo()
        notify(.history)
    }

    public func redo() {
        guard undoManager.canRedo else { return }
        undoManager.redo()
        notify(.history)
    }

    // MARK: Editing commands

    public func deleteSelection() {
        guard !selection.isEmpty else { return }
        var document = self.document
        document.items.removeAll { selection.contains($0.id) }
        // What held the canvas out may be gone.
        commit(fitted(document, holding: []), selecting: [], actionName: String(localized: "Delete", bundle: .module))
    }

    /// Removes the selected marks as one undoable Cut step (caller writes them to the pasteboard first).
    public func cutSelection() {
        guard !selection.isEmpty else { return }
        var document = self.document
        document.items.removeAll { selection.contains($0.id) }
        commit(fitted(document, holding: []), selecting: [], actionName: String(localized: "Cut", bundle: .module))
    }

    /// Inserts pasted marks with fresh IDs and canvas-clamped offsets, selecting the newly pasted marks.
    @discardableResult
    public func pasteAnnotations(
        _ marks: [Annotation],
        offset: CGSize = CGSize(width: AnnotationPasteboard.pasteOffset, height: AnnotationPasteboard.pasteOffset)
    ) -> [Annotation.ID] {
        var prepared = AnnotationPasteboard.preparedForPaste(marks, into: document, offset: offset)
        guard !prepared.isEmpty else { return [] }
        // Keep spotlight dimming consistent across all spots in the document.
        if let existingDimming = document.spots.first?.dimming {
            for index in prepared.indices {
                if case .spotlight(var spot) = prepared[index].shape {
                    spot.dimming = existingDimming
                    prepared[index].shape = .spotlight(spot)
                }
            }
        }
        var updated = document
        updated.items.append(contentsOf: prepared)
        let ids = prepared.map(\.id)
        commit(fitted(updated, holding: ids), selecting: ids, actionName: String(localized: "Paste", bundle: .module))
        return ids
    }

    /// Whether the document differs from the original unmodified capture.
    public var canRevertToOriginal: Bool { !document.isEmpty }

    /// Undoably clears every mark, crop, background, transform, and watermark back to the original capture.
    public func revertToOriginal() {
        let original = AnnotationDocument(pixelSize: document.pixelSize, scale: originalScale)
        guard document != original else { return }
        nextCounterOverrides.removeAll()
        keepPicture(base, for: nil, adjustments: nil)
        commit(original, selecting: [], actionName: String(localized: "Revert to Original", bundle: .module))
    }

    /// Copies the selected marks a little down and to the right, and selects the copies.
    public func duplicateSelection() {
        let originals = selectedItems
        guard !originals.isEmpty else { return }
        let offset = 10 * document.scale
        var document = self.document
        var copies: [Annotation.ID] = []
        for original in originals {
            var copy = original.translated(by: CGSize(width: offset, height: offset))
            copy.id = UUID()
            if case .counter(var counter) = copy.shape {
                counter.value = document.nextCounterValue(for: counter.numbering)
                copy.shape = .counter(counter)
            }
            document.items.append(copy)
            copies.append(copy.id)
        }
        commit(fitted(document, holding: copies), selecting: copies, actionName: String(localized: "Duplicate", bundle: .module))
    }

    /// Moves the selected marks by `points` of the captured screen.
    public func nudgeSelection(by points: CGSize) {
        guard !selection.isEmpty else { return }
        let delta = CGSize(width: points.width * document.scale, height: points.height * document.scale)
        var document = self.document
        for id in selection {
            guard let index = document.index(of: id) else { continue }
            document.items[index] = document.items[index].translated(by: delta)
        }
        commit(fitted(document, holding: selection), actionName: String(localized: "Move", bundle: .module))
    }

    /// Brings the selected marks to the front.
    public func bringSelectionToFront() {
        var document = self.document
        let moving = document.items.filter { selection.contains($0.id) }
        document.items.removeAll { selection.contains($0.id) }
        document.items.append(contentsOf: moving)
        commit(document, actionName: String(localized: "Bring to Front", bundle: .module))
    }

    /// Sends the selected marks to the back.
    public func sendSelectionToBack() {
        var document = self.document
        let moving = document.items.filter { selection.contains($0.id) }
        document.items.removeAll { selection.contains($0.id) }
        document.items.insert(contentsOf: moving, at: 0)
        commit(document, actionName: String(localized: "Send to Back", bundle: .module))
    }

    /// Moves the selected marks one step toward the front while preserving their relative order.
    public func bringForward() {
        guard !selection.isEmpty, document.items.count > 1 else { return }
        let selected = Set(selection)
        var document = self.document
        var moved = false
        for index in stride(from: document.items.count - 2, through: 0, by: -1) {
            if selected.contains(document.items[index].id), !selected.contains(document.items[index + 1].id) {
                document.items.swapAt(index, index + 1)
                moved = true
            }
        }
        guard moved else { return }
        commit(document, actionName: String(localized: "Bring Forward", bundle: .module))
    }

    /// Moves the selected marks one step toward the back while preserving their relative order.
    public func sendBackward() {
        guard !selection.isEmpty, document.items.count > 1 else { return }
        let selected = Set(selection)
        var document = self.document
        var moved = false
        for index in 1..<document.items.count {
            if selected.contains(document.items[index].id), !selected.contains(document.items[index - 1].id) {
                document.items.swapAt(index, index - 1)
                moved = true
            }
        }
        guard moved else { return }
        commit(document, actionName: String(localized: "Send Backward", bundle: .module))
    }

    /// Crops to `rect` (pixels; reaching past the capture adds canvas there). The crop is the canvas as
    /// set from then on: marks it cuts through stay cut until they are moved or changed.
    public func crop(to rect: CGRect) {
        var document = self.document
        document.canvas = rect.standardized.integral
        document.canvasBeforeGrowing = nil
        commit(document, actionName: String(localized: "Crop", bundle: .module))
    }

    /// Turns, flips, or resizes the whole picture, the marks and the canvas with it, as one undoable step.
    /// A resize asks for the canvas's new size in pixels. A picture that cannot be made, such as one too
    /// large for the memory there is, changes nothing and beeps.
    public func apply(_ operation: PictureOperation) {
        guard let updated = document.applying(operation) else { return }
        // Made before anything is kept, so it is not made twice and a failure leaves the document alone.
        guard let image = updated.picture(from: base) else {
            NSSound.beep()
            return
        }
        keepPicture(image, for: updated.transform, adjustments: updated.adjustments?.normalized)
        commit(updated, actionName: Self.actionName(for: operation))
    }

    private static func actionName(for operation: PictureOperation) -> String {
        switch operation {
        case .rotateRight: String(localized: "Rotate Right", bundle: .module)
        case .rotateLeft: String(localized: "Rotate Left", bundle: .module)
        case .flipHorizontally: String(localized: "Flip Horizontal", bundle: .module)
        case .flipVertically: String(localized: "Flip Vertical", bundle: .module)
        case .resize: String(localized: "Resize Image", bundle: .module)
        }
    }

    /// Chooses the shape the crop frame keeps.
    public func setCropRatio(_ ratio: CropRatio) {
        guard ratio != cropRatio else { return }
        cropRatio = ratio
        notify(.settings)
    }

    /// The finished picture, rendered off the main actor.
    public func render() async -> CGImage? {
        await AnnotationRenderer.render(document, base: base)
    }
}

/// Where the capture's reading for one tool stands, as the style capsule tells it.
enum ReadingStatus {
    /// Nothing to tell: not begun, or what it found is in.
    case resting
    /// Under way.
    case finding
    case partial
    /// The capture could not be read: it is read again on request, or the next time the tool is in hand.
    case failed
}

/// One tool's reading of the capture's text, from the first time the tool is in hand: the redaction
/// tool's suggestions, or the lines the highlighter snaps to. One phase at a time, so a reading is never
/// under way and failed at once, never holds a task it is not waiting on, and never keeps what it found
/// once it is forgotten.
private struct ToolReading<Value> {
    enum Phase {
        /// Not begun, or forgotten: begun the next time its tool is in hand.
        case idle
        /// Under way, over the combined images it saw.
        case finding(Task<Void, Never>, previous: Value?, over: [Annotation])
        /// What it found, over the combined images it saw.
        case found(Value, over: [Annotation])
        case partial(Value, over: [Annotation])
        /// The capture could not be read.
        case failed
    }

    private(set) var phase = Phase.idle

    /// What it found, once it is in.
    var value: Value? {
        switch phase {
        case .finding(_, let previous, _): previous
        case .found(let value, _), .partial(let value, _): value
        case .idle, .failed: nil
        }
    }

    var status: ReadingStatus {
        switch phase {
        case .idle, .found: .resting
        case .finding: .finding
        case .partial: .partial
        case .failed: .failed
        }
    }

    /// Whether the tool needs a first reading or can retry an incomplete or failed one.
    var canBegin: Bool {
        switch phase {
        case .idle, .partial, .failed: true
        case .finding, .found: false
        }
    }

    /// The combined images it saw, while it is under way or in: one made before an image was combined,
    /// moved, or removed describes a picture that is gone.
    var readOver: [Annotation]? {
        switch phase {
        case .finding(_, _, let images), .found(_, let images), .partial(_, let images): images
        case .idle, .failed: nil
        }
    }

    mutating func begin(_ task: Task<Void, Never>, over images: [Annotation]) {
        phase = .finding(task, previous: value, over: images)
    }

    /// Lands what the reading under way found, or nil when it failed.
    mutating func finish(with found: (value: Value, isPartial: Bool)?) {
        guard case .finding(_, let previous, let images) = phase else { return }
        if let found {
            phase = found.isPartial ? .partial(found.value, over: images) : .found(found.value, over: images)
        } else {
            phase = previous.map { .partial($0, over: images) } ?? .failed
        }
    }

    mutating func cancel() {
        guard case .finding(let task, let previous, let images) = phase else { return }
        task.cancel()
        phase = previous.map { .partial($0, over: images) } ?? .idle
    }

    /// Lets go of it, stopping it first when it is under way.
    mutating func forget() {
        cancel()
        phase = .idle
    }
}
