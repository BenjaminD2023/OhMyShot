import AppKit
import ImageIO
import OMSCore
import OMSDesign

/// Pins: things kept above every app's windows, for reference while working — a capture, a picture from
/// the clipboard or a file, or the clipboard's text or color. Each is its own small window: dragged to move, scrolled or pinched to
/// zoom, Option-scrolled to fade, moved with the arrows, closed with Escape, its close button, or a
/// middle click; its menu holds the rest. A locked pin lets every click through and is unlocked from the
/// menu bar. A pin keeps its own copy of the picture, so it outlives the capture's place in the history.
/// A picture's text can be selected in place with Live Text, as in Preview. While Settings brings pins back after a
/// relaunch, the pins open are kept on disk as they change (`PinArchive`) and open again at the next launch; a pin
/// left on no display when the displays change, or when it comes back, moves onto the nearest one.
public final class PinController {
    /// What is pinned and where it came from.
    public struct Pin {
        public let id: UUID
        public let content: Content
        public let origin: Origin
        /// When it was pinned: a capture whose file changed since holds a picture other than the pin's.
        public let pinnedAt: Date
        /// Its capture as the history kept it, a PNG: the pin's picture on the background the capture was put on, for a pin
        /// laid over the area it was taken from, which shows the capture without it. What the pin hands over in place of
        /// its capture's file. Nil for a pin that shows all of its picture.
        public let onBackground: Data?
        /// Whether handing the capture over requires its background, even when the saved background is missing.
        public let requiresBackground: Bool
        /// Incremented whenever the pin's own pixels are replaced in place (edited or transformed).
        public let imageRevision: UInt64
        /// Optional custom capture shortcut output profile captured at pin time.
        public let output: ScreenshotOutput?
        /// Optional custom capture shortcut clipboard format captured at pin time.
        public let clipboardFormat: ClipboardFormat?

        init(
            id: UUID, content: Content, origin: Origin, pinnedAt: Date = .now, onBackground: Data? = nil, requiresBackground: Bool? = nil,
            imageRevision: UInt64 = 0, output: ScreenshotOutput? = nil, clipboardFormat: ClipboardFormat? = nil
        ) {
            self.id = id
            self.content = content
            self.origin = origin
            self.pinnedAt = pinnedAt
            self.onBackground = onBackground
            self.requiresBackground = requiresBackground ?? (onBackground != nil)
            self.imageRevision = imageRevision
            self.output = output
            self.clipboardFormat = clipboardFormat
        }

        /// Whether a capture's file last written at `date` still holds the pin's picture: it was not written since.
        public func shows(fileChangedAt date: Date) -> Bool {
            date <= pinnedAt
        }

        public nonisolated static func pictureForHandOver(
            _ image: CGImage, onBackground: Data?, requiresBackground: Bool
        ) throws -> CGImage {
            guard let onBackground else {
                guard !requiresBackground else { throw ImageExporter.ExportError.cannotRead }
                return image
            }
            guard let source = CGImageSourceCreateWithData(onBackground as CFData, nil),
                  let read = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw ImageExporter.ExportError.cannotRead }
            return read
        }

        /// A picture pin's own picture as a file to drag out: the file it was opened from while that is there, else a
        /// PNG of it in the temporary folder. Nil for a text or color pin, or when the PNG cannot be written.
        public func ownFile() -> URL? {
            guard case .image(let image, let scale) = content else { return nil }
            if pinnedAt != .distantPast, case .file(let url) = origin, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                return url
            }
            let suffix = imageRevision > 0 ? "-\(imageRevision)" : ""
            let tempURL = FileManager.default.temporaryDirectory.appending(path: "OhMyShot Pin \(id.uuidString)\(suffix).png")
            if FileManager.default.fileExists(atPath: tempURL.path(percentEncoded: false)) {
                return tempURL
            }
            do {
                try ImageExporter.write(ImageExporter.encoded(image, as: .png, pixelsPerPoint: Double(scale)), to: tempURL)
                return tempURL
            } catch {
                return nil
            }
        }
    }

    public enum Content {
        /// A picture, at `scale` pixels per point.
        case image(CGImage, scale: CGFloat)
        case text(String)
        case color(PinColor)
    }

    public nonisolated enum Origin: Equatable, Codable, Sendable {
        /// A capture in the history.
        case capture(UUID)
        case file(URL)
        case clipboard
    }

    /// What a picture pin's menu does beyond the window itself; the composition root has the history,
    /// the editor, and the OCR panel. Text and color pins copy their own text and values.
    public struct Actions {
        /// Legacy notification with no completion; only `copyAsync` confirms a clipboard write.
        public var copy: (Pin) -> Void
        public var copyAsync: ((Pin) async -> Bool)?
        public var save: (Pin) -> Void
        public var saveAs: (Pin) -> Void
        public var annotate: (Pin) -> Void
        public var recognizeText: (Pin) -> Void
        public var translate: ((Pin) -> Void)?
        /// The file a picture pin hands over when Option-dragged into another app; nil when it could not be made, which
        /// the app says, and then nothing goes. Left out, the pin's own picture goes (`Pin.ownFile()`).
        public var fileForDrag: ((Pin) -> URL?)?

        public init(
            copy: @escaping (Pin) -> Void,
            save: @escaping (Pin) -> Void,
            saveAs: @escaping (Pin) -> Void,
            annotate: @escaping (Pin) -> Void,
            recognizeText: @escaping (Pin) -> Void,
            translate: ((Pin) -> Void)? = nil,
            fileForDrag: ((Pin) -> URL?)? = nil,
            copyAsync: ((Pin) async -> Bool)? = nil
        ) {
            self.copy = copy
            self.copyAsync = copyAsync
            self.save = save
            self.saveAs = saveAs
            self.annotate = annotate
            self.recognizeText = recognizeText
            self.translate = translate
            self.fileForDrag = fileForDrag
        }
    }

    /// Snapshot of a recently closed pin for bounded undo restoration.
    struct ClosedSnapshot {
        let record: PinArchive.Record
        let onBackground: Data?
        let rotationSteps: Int
        let flippedHorizontal: Bool
        let flippedVertical: Bool
        var png: Data?
        var encoding: Task<Data?, Never>?

        var byteCount: Int {
            let textBytes = if case .text(let text) = record.content { text.utf8.count } else { 0 }
            return textBytes + (png?.count ?? 0) + (onBackground?.count ?? 0)
        }
    }

    static let maxClosedPins = 5
    static let closedByteLimit = 24 * 1024 * 1024

    /// Pins opened, closed, hidden, shown, locked, or unlocked: what captures include and the menu bar's
    /// entries follow.
    public var onChange: (() -> Void)?
    /// Optional direct image translation hook for picture pins (fallback when `Actions.translate` is nil).
    public var onTranslate: ((CGImage) -> Void)?

    private let settings: SettingsStore
    private let actions: Actions
    /// Back to front, as they are stacked: a pin opened or clicked goes last.
    private var windows: [PinWindow] = []
    private var closedPins: [ClosedSnapshot] = []
    var closedBytes: Int { closedPins.reduce(0) { $0 + $1.byteCount } }
    private let textReader = PinTextReader()
    private var windowLease: ActiveResources.Lease?
    public private(set) var areHidden = false
    private let archive = PinArchive()
    /// Whether the pins are kept for the next launch, as Settings says; asked again when Settings changes.
    private var isKeeping: Bool
    /// The next write of what is kept, a moment after a change, so a whole drag or zoom writes once.
    private var pendingSave: Task<Void, Never>?

    public init(settings: SettingsStore, actions: Actions) {
        self.settings = settings
        self.actions = actions
        isKeeping = settings.pinsComeBack
    }

    public var isEmpty: Bool { windows.isEmpty }
    public var count: Int { windows.count }
    public var hasLockedPins: Bool { windows.contains { $0.isLocked } }
    public var canRestoreClosedPin: Bool { !closedPins.isEmpty }

    /// The pins' windows, for captures to include as they are on screen: none while they are hidden or
    /// when Settings leaves pins out of captures.
    public var capturedWindowIDs: Set<CGWindowID> {
        guard settings.pinsAppearInCaptures, !areHidden else { return [] }
        return Set(windows.map { CGWindowID($0.windowNumber) })
    }

    private var appearance: PinAppearance {
        PinAppearance(cornerRadius: CGFloat(settings.pinCornerRadius), shadow: settings.pinShadow, border: settings.pinBorder)
    }

    /// Pins `image`: over `area` (global points) at its own size when it came from there, else centered
    /// on the pointer's display. A scale below 1 is kept, for a picture resized to fewer pixels than points; one that is
    /// no scale at all is taken as 1. `onBackground` is its capture as kept, for a pin over the area without its background
    /// (`Pin.onBackground`).
    @discardableResult
    public func pin(
        _ image: CGImage, scale: CGFloat, origin: Origin, over area: CGRect? = nil, onBackground: Data? = nil,
        output: ScreenshotOutput? = nil, clipboardFormat: ClipboardFormat? = nil
    ) -> UUID {
        open(.image(image, scale: scale.isFinite && scale > 0 ? scale : 1), origin: origin, over: area, onBackground: onBackground, output: output, clipboardFormat: clipboardFormat)
    }

    /// Pins text on a card, centered on the pointer's display.
    @discardableResult
    public func pin(text: String) -> UUID {
        open(.text(text), origin: .clipboard, over: nil)
    }

    /// Pins a color as a swatch with its value, centered on the pointer's display.
    @discardableResult
    public func pin(color: PinColor) -> UUID {
        open(.color(color), origin: .clipboard, over: nil)
    }

    private func open(
        _ content: Content, origin: Origin, over area: CGRect?, onBackground: Data? = nil,
        output: ScreenshotOutput? = nil, clipboardFormat: ClipboardFormat? = nil
    ) -> UUID {
        if areHidden { setHidden(false) }
        let size = PinWindow.baseSize(of: content)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var placed = PinGeometry.initialFrame(size: size, requested: area, visible: visible)
        // Pins from elsewhere step aside from one already in their place, staying inside the screen.
        if area == nil {
            placed.frame = PinGeometry.cascaded(placed.frame, avoiding: windows.map(\.frame), in: visible)
        }
        let pin = Pin(id: UUID(), content: content, origin: origin, onBackground: onBackground, output: output, clipboardFormat: clipboardFormat)
        let window = add(pin, frame: placed.frame, zoom: placed.zoom)
        window.show()
        if isKeeping, case .image(let image, _) = content { archive.keepPicture(image, onBackground: onBackground, id: pin.id) }
        VoiceOver.announce(String(localized: "Pinned.", bundle: .module), from: window, priority: .medium)
        changed()
        return pin.id
    }

    /// A pin's window, not yet shown, in front of the others once it is.
    private func add(_ pin: Pin, frame: CGRect, zoom: CGFloat, opacity: CGFloat = 1) -> PinWindow {
        let window = PinWindow(pin: pin, frame: frame, zoom: zoom, opacity: opacity, appearance: appearance, actions: actions, textReader: textReader)
        window.onClose = { [weak self] in self?.close($0) }
        window.onCloseAll = { [weak self] in self?.closeAll() }
        window.onChange = { [weak self] in self?.changed() }
        window.onAdjust = { [weak self] in self?.scheduleSave() }
        window.onImageUpdated = { [weak self] updated in
            guard let self else { return }
            if self.isKeeping, case .image(let image, _) = updated.pin.content {
                self.archive.keepPicture(image, onBackground: updated.pin.onBackground, id: updated.pin.id, revision: updated.pin.imageRevision)
                self.scheduleSave()
            }
        }
        window.onRaise = { [weak self] in self?.raise($0) }
        window.onTranslateImage = { [weak self] image in self?.onTranslate?(image) }
        window.hasTranslateImageHandler = { [weak self] in self?.onTranslate != nil }
        windows.append(window)
        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
        return window
    }

    /// Restores the most recently closed pin (LIFO, up to the last 5 closed pins) with its previous
    /// frame, opacity, rotation/flip state, and per-pin shadow/border overrides.
    @discardableResult
    public func restoreLastClosedPin() -> Bool {
        guard let snapshot = closedPins.popLast() else { return false }
        if let encoding = snapshot.encoding {
            Task { [weak self] in
                if let png = await encoding.value { _ = self?.restore(snapshot, png: png) }
                else { NSSound.beep() }
            }
            return true
        }
        return restore(snapshot, png: snapshot.png)
    }

    private func restore(_ snapshot: ClosedSnapshot, png: Data?) -> Bool {
        let record = snapshot.record
        let picture = png.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        guard let pin = record.pin(picture: picture, onBackground: snapshot.onBackground) else { return false }
        if areHidden { setHidden(false) }
        let restoredFrame = PinGeometry.recovered(record.frame, on: Self.screens) ?? record.frame
        let window = add(pin, frame: restoredFrame, zoom: record.zoom, opacity: record.opacity)
        window.restoreState(from: snapshot)
        if record.locked { window.setLocked(true) }
        window.show()
        if isKeeping, let picture {
            archive.keepPicture(picture, onBackground: snapshot.onBackground, id: pin.id, revision: pin.imageRevision)
        }
        VoiceOver.announce(String(localized: "Restored closed pin.", bundle: .module), from: window, priority: .medium)
        changed()
        return true
    }

    /// Opens the pins that were open when the app last quit, where they were (on the nearest display when theirs is
    /// gone) and hidden if they were. While Settings doesn't keep pins, removes what an earlier launch kept instead.
    public func restore() {
        guard isKeeping else { return archive.removeAll() }
        archive.load { [weak self] manifest, pictures, onBackground in self?.reopen(manifest, pictures: pictures, onBackground: onBackground) }
    }

    private func reopen(_ manifest: PinArchive.Manifest, pictures: [UUID: CGImage], onBackground: [UUID: Data]) {
        // A pin opened while these were read keeps the pins shown or hidden as they are now.
        let hidden = windows.isEmpty ? manifest.hidden : areHidden
        let screens = Self.screens
        for record in manifest.pins where !windows.contains(where: { $0.pin.id == record.id }) {
            guard let pin = record.pin(picture: pictures[record.id], onBackground: onBackground[record.id]) else { continue }
            let zoom = PinGeometry.keptZoom(record.zoom)
            let base = PinWindow.baseSize(of: pin.content)
            // Its size from its own size and zoom, its top left corner where it was.
            let kept = CGRect(x: record.frame.minX, y: record.frame.maxY - base.height * zoom, width: base.width * zoom, height: base.height * zoom)
            let frame = PinGeometry.recovered(kept, on: screens) ?? kept
            let window = add(pin, frame: frame, zoom: zoom, opacity: record.opacity)
            if record.shadowOverride != nil || record.borderOverride != nil || record.isTransformed != nil {
                window.restoreArchiveOverrides(shadow: record.shadowOverride, border: record.borderOverride, isTransformed: record.isTransformed)
            }
            if record.locked { window.setLocked(true) }
            if !hidden { window.show() }
        }
        guard !windows.isEmpty else { return }
        areHidden = hidden
        changed()
    }

    /// Settings turned keeping pins for the next launch on or off: what is open is written at once, or all that was
    /// kept goes.
    public func keepingChanged() {
        guard settings.pinsComeBack != isKeeping else { return }
        isKeeping = settings.pinsComeBack
        guard isKeeping else {
            pendingSave?.cancel()
            pendingSave = nil
            return archive.removeAll()
        }
        for window in windows {
            if case .image(let image, _) = window.pin.content {
                archive.keepPicture(image, onBackground: window.pin.onBackground, id: window.pin.id, revision: window.pin.imageRevision)
            }
        }
        saveNow()
    }

    /// The app is quitting: what changed and isn't written yet is, and every write asked for is finished first.
    public func finishKeeping() {
        if pendingSave != nil { saveNow(waits: true) } else { archive.finish() }
    }

    /// The displays changed: a pin no longer on any of them moves onto the nearest, inside its visible frame.
    public func displaysChanged() {
        let screens = Self.screens
        for window in windows {
            guard let moved = PinGeometry.recovered(window.frame, on: screens) else { continue }
            window.move(by: CGVector(dx: moved.minX - window.frame.minX, dy: moved.minY - window.frame.minY))
        }
    }

    private static var screens: [(frame: CGRect, visible: CGRect)] {
        NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
    }

    /// Hides every pin, or shows them again where they were.
    public func setHidden(_ hidden: Bool) {
        guard hidden != areHidden, !windows.isEmpty || !hidden else { return }
        areHidden = hidden
        for window in windows {
            window.setWindowHidden(hidden)
        }
        changed()
    }

    public func unlockAll() {
        for window in windows { window.setLocked(false) }
    }

    public func closeAll() {
        guard !windows.isEmpty else { return }
        for window in windows {
            recordClosed(window)
            window.tearDown()
            if isKeeping { archive.forget(window.pin.id) }
        }
        windows.removeAll()
        finishClosing()
    }

    /// Whether an open picture pin is backed by `captureID`.
    public func contains(captureID: UUID) -> Bool {
        windows.contains { $0.pin.origin == .capture(captureID) && $0.isPicture }
    }

    /// Refreshes any open picture pin backed by `captureID` when the underlying capture is edited.
    public func update(captureID: UUID, image: CGImage, scale: CGFloat) {
        let safeScale = scale.isFinite && scale > 0 ? scale : 1
        for window in windows where window.pin.origin == .capture(captureID) && window.isPicture {
            window.updateImage(image, scale: safeScale)
        }
    }

    /// Refreshes a specific open picture pin by its own ID after editing, detaching stale file/capture origin for drag.
    public func update(pinID: UUID, image: CGImage, scale: CGFloat) {
        let safeScale = scale.isFinite && scale > 0 ? scale : 1
        for window in windows where window.pin.id == pinID && window.isPicture {
            window.updateImage(image, scale: safeScale, options: .init(detachOrigin: true))
        }
    }

    /// Settings changed how pins look.
    public func appearanceChanged() {
        let appearance = appearance
        for window in windows { window.apply(appearance) }
    }

    private func recordClosed(_ window: PinWindow) {
        guard var snapshot = window.closedSnapshot(), snapshot.byteCount <= Self.closedByteLimit else { return }
        if case .image(let image, _) = window.pin.content {
            let id = snapshot.record.id
            let encoding = Task {
                guard !Task.isCancelled else { return nil as Data? }
                return try? await ImageExporter.encode(image, as: .png)
            }
            snapshot.encoding = encoding
            Task { [weak self] in
                let bytes = await encoding.value
                guard let self, let index = closedPins.firstIndex(where: { $0.record.id == id }),
                      closedPins[index].encoding == encoding else { return }
                closedPins[index].encoding = nil
                if let bytes, closedPins[index].byteCount + bytes.count <= Self.closedByteLimit {
                    closedPins[index].png = bytes
                } else {
                    closedPins.remove(at: index)
                }
                trimClosedPins()
                onChange?()
            }
        }
        closedPins.append(snapshot)
        trimClosedPins()
    }

    private func trimClosedPins() {
        while closedPins.count > Self.maxClosedPins || closedBytes > Self.closedByteLimit {
            closedPins.removeFirst().encoding?.cancel()
        }
    }

    /// Closes a specific open pin by id (used by tests and programmatic callers).
    @discardableResult
    func close(id: UUID) -> Bool {
        guard let window = windows.first(where: { $0.pin.id == id }) else { return false }
        close(window)
        return true
    }

    /// The open pin window for `id`, for internal unit test verification.
    func window(for id: UUID) -> PinWindow? {
        windows.first { $0.pin.id == id }
    }

    /// The most recently added pin window, for internal unit test verification.
    var newestWindow: PinWindow? { windows.last }

    /// A pin clicked is in front of the others, and is kept so.
    private func raise(_ window: PinWindow) {
        guard windows.last !== window, let index = windows.firstIndex(where: { $0 === window }) else { return }
        windows.append(windows.remove(at: index))
        scheduleSave()
    }

    private func close(_ window: PinWindow) {
        recordClosed(window)
        window.tearDown()
        windows.removeAll { $0 === window }
        if isKeeping { archive.forget(window.pin.id) }
        finishClosing()
    }

    private func finishClosing() {
        if windows.isEmpty {
            windowLease = nil
            areHidden = false
            textReader.release()
            MemoryRelief.returnFreedPages()
        }
        onChange?()
        // With the last pin gone, what was kept goes at once.
        if windows.isEmpty { saveNow() } else { scheduleSave() }
    }

    /// Pins opened, closed, hidden, shown, locked, or unlocked: captures and the menu bar follow, and what is kept.
    private func changed() {
        onChange?()
        scheduleSave()
    }

    /// Writes what is kept a moment after a change, once for a whole drag or zoom.
    private func scheduleSave() {
        guard isKeeping, pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Writes what is kept now, or with no pin open removes it; `waits` until that is on disk.
    private func saveNow(waits: Bool = false) {
        pendingSave?.cancel()
        pendingSave = nil
        guard isKeeping else { return }
        var pictures: [UUID: CGImage] = [:], onBackground: [UUID: Data] = [:]
        for window in windows {
            if case .image(let image, _) = window.pin.content { pictures[window.pin.id] = image }
            onBackground[window.pin.id] = window.pin.onBackground
        }
        archive.save(
            PinArchive.Manifest(hidden: areHidden, pins: windows.compactMap(\.record)), pictures: pictures, onBackground: onBackground, waits: waits
        )
    }

    #if DEBUG
    /// The newest pin, for scripted checks.
    public var debugSummary: String {
        windows.map { "\(NSStringFromRect($0.frame)) zoom=\(String(format: "%.2f", $0.zoom)) opacity=\(String(format: "%.2f", $0.opacity)) locked=\($0.isLocked) key=\($0.isKeyWindow) id=\($0.windowNumber)" }
            .joined(separator: "; ")
    }

    /// The newest pin's window frame, for scripted checks.
    public var newestFrame: CGRect? { windows.last?.frame }

    /// Opens a pin of `content` at `zoom` behind the desktop picture of the main display, in the light or
    /// dark appearance and without its shadow, with Close and More showing as on hover when `controls`, for
    /// a scripted capture of how pins draw: the window server captures only windows on a display, and there
    /// nothing shows. It is no pin of the controller's; the caller orders it out.
    public func debugHiddenPin(_ content: Content, zoom: CGFloat, dark: Bool, controls: Bool = false) -> NSWindow {
        let base = PinWindow.baseSize(of: content)
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let window = PinWindow(
            pin: Pin(id: UUID(), content: content, origin: .clipboard),
            frame: CGRect(x: visible.minX + 40, y: visible.minY + 40, width: base.width * zoom, height: base.height * zoom),
            zoom: zoom, appearance: appearance, actions: actions, textReader: textReader
        )
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.hasShadow = false
        window.orderFrontRegardless()
        if controls { window.debugShowControls() }
        window.displayIfNeeded()
        return window
    }

    /// Reads the text of a picture pin from `debugHiddenPin` and waits for it, selecting all of it when
    /// `selectAll`: how many characters Live Text found, 0 for none.
    public func debugReadText(in window: NSWindow, selectAll: Bool) async -> Int {
        guard let pin = window as? PinWindow else { return 0 }
        return await pin.debugReadText(selectAll: selectAll)
    }

    /// Selects part of a text card's text, for scripted renders of a selection.
    public func debugSelectText(in window: NSWindow, range: NSRange) {
        (window as? PinWindow)?.debugSelectText(range)
    }

    /// Lets the text reader go, as closing the last pin does.
    public func debugReleaseTextReader() {
        textReader.release()
    }

    /// Acts on the newest pin as its controls would, for scripted checks.
    public func debugAct(zoom: CGFloat? = nil, opacity: CGFloat? = nil, locked: Bool? = nil, move: CGVector? = nil) {
        guard let window = windows.last else { return }
        if let zoom { window.setZoom(zoom) }
        if let opacity { window.setOpacity(opacity) }
        if let locked { window.setLocked(locked) }
        if let move { window.move(by: move) }
    }
    #endif
}
