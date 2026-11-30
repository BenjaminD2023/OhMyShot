import CoreGraphics
import Foundation
import ImageIO
import OMSCore
import OSLog

/// The pins open now, kept on disk so they come back after the app quits, updates, or crashes: `Pins.json` holds each
/// pin's kind, place, zoom, opacity, and lock, its text or color, when it was pinned, and whether the pins were hidden;
/// each picture is a PNG beside it, named by its pin, as is the capture of a pin that shows it without the background it
/// was put on (`PinController.Pin.onBackground`). Nothing is there while no pin is open. Reads and writes go through one
/// queue of their own, in the order they were asked for, so a picture is on disk before the list that names it.
nonisolated final class PinArchive: Sendable {
    /// One pin as it is kept.
    struct Record: Codable, Equatable, Sendable {
        enum Content: Codable, Equatable, Sendable {
            /// The picture is `<id>.png`, at `scale` pixels per point; its capture on its background, when it has one,
            /// `<id>-background.png`.
            case picture(scale: CGFloat)
            case text(String)
            /// The color as it came: its color space's name and its components.
            case color(space: String, components: [CGFloat])
        }

        var id: UUID
        var content: Content
        var origin: PinController.Origin
        /// The window's frame, in global points.
        var frame: CGRect
        var zoom: CGFloat
        var opacity: CGFloat
        var locked: Bool
        /// When it was pinned, in seconds since 2001 (`Date.timeIntervalSinceReferenceDate`): to the fraction, which the
        /// list's ISO 8601 dates drop, while Capture Area and Pin writes its capture's file in the second before it pins.
        /// Nil in a list kept before pins kept it.
        var pinnedAt: TimeInterval?
        /// Whether a capture's background is required for handover. Nil in lists written before this was recorded.
        var requiresBackground: Bool?
        /// Per-pin shadow override; nil follows global Settings.
        var shadowOverride: Bool?
        /// Per-pin border override; nil follows global Settings.
        var borderOverride: Bool?
        /// Whether a picture pin was rotated or flipped in place (its archived PNG already holds the transformed image).
        var isTransformed: Bool?
        var imageRevision: UInt64?
        var output: ScreenshotOutput?
        var clipboardFormat: ClipboardFormat?
    }

    struct Manifest: Codable, Equatable, Sendable {
        var hidden: Bool
        /// Back to front, as they are stacked: the last is in front.
        var pins: [Record]
    }

    let folder: URL
    private let queue = DispatchQueue(label: "OhMyShot.pins.archive", qos: .utility)

    init(folder: URL = AppFolders.support.appending(path: "Pins", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    private var manifestURL: URL { folder.appending(path: "Pins.json") }

    private func pictureURL(_ id: UUID, revision: UInt64?) -> URL {
        let suffix = revision.flatMap { $0 == 0 ? nil : "-\($0)" } ?? ""
        return folder.appending(path: "\(id.uuidString)\(suffix).png")
    }

    private func backgroundURL(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString)-background.png") }

    private func hasReadableBackground(_ id: UUID) -> Bool {
        let url = backgroundURL(id)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true,
              FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0
        else { return false }
        return true
    }

    /// Writes a pin's picture, and its capture on its background when it has one (`PinController.Pin.onBackground`),
    /// once, as it opens or as keeping begins.
    func keepPicture(_ image: CGImage, onBackground: Data? = nil, id: UUID, revision: UInt64 = 0) {
        queue.async { [self] in writePicture(image, onBackground: onBackground, id: id, revision: revision) }
    }

    /// On the queue: writes a pin's picture, its capture on its background first, so a picture on disk has it beside it.
    private func writePicture(_ image: CGImage, onBackground: Data?, id: UUID, revision: UInt64?) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let onBackground {
                writeBackground(onBackground, id: id)
            } else {
                try? FileManager.default.removeItem(at: backgroundURL(id))
            }
            try ImageExporter.write(ImageExporter.encoded(image, as: .png), to: pictureURL(id, revision: revision))
        } catch {
            Log.app.error("Could not keep a pin's picture: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func writeBackground(_ data: Data, id: UUID) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ImageExporter.write(data, to: backgroundURL(id))
        } catch {
            Log.app.error("Could not keep a pin's capture on its background: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes the list of pins, and each of `pictures` (the open picture pins', by pin) that isn't on disk, as one whose
    /// first write failed, with its capture on its background from `onBackground`; or with no pin removes everything
    /// kept. `waits` when the app is about to quit: until the list is written, and every picture asked for before it.
    func save(_ manifest: Manifest, pictures: [UUID: CGImage] = [:], onBackground: [UUID: Data] = [:], waits: Bool = false) {
        let write: @Sendable () -> Void = { [self] in
            if manifest.pins.isEmpty {
                try? FileManager.default.removeItem(at: folder)
                return
            }
            for record in manifest.pins {
                guard let image = pictures[record.id] else { continue }
                guard ensurePicture(image, for: record, background: onBackground[record.id]) else { return }
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder.records.encode(manifest).write(to: manifestURL, options: .atomic)
                removeUnreferencedPictures(in: manifest)
            } catch {
                Log.app.error("Could not keep the pins: \(error.localizedDescription, privacy: .public)")
            }
        }
        if waits { queue.sync(execute: write) } else { queue.async(execute: write) }
    }

    private func ensurePicture(_ image: CGImage, for record: Record, background: Data?) -> Bool {
        let path = pictureURL(record.id, revision: record.imageRevision).path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            writePicture(image, onBackground: background, id: record.id, revision: record.imageRevision)
            return FileManager.default.fileExists(atPath: path)
        }
        if let background, !hasReadableBackground(record.id) { writeBackground(background, id: record.id) }
        return true
    }

    /// Removes a closed pin's picture, and its capture on its background; the list follows with the next save.
    func forget(_ id: UUID) {
        queue.async { [self] in
            for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
                where file.hasPrefix(id.uuidString) && file.hasSuffix(".png") {
                try? FileManager.default.removeItem(at: folder.appending(path: file))
            }
        }
    }

    /// Removes everything kept.
    func removeAll() {
        queue.async { [folder] in try? FileManager.default.removeItem(at: folder) }
    }

    /// Reads what was kept: the list, and each picture it names, decoded. A pin whose picture can't be read is left
    /// out, and a picture no pin names (its pin closed as the app stopped) is removed, as are pictures with no list at
    /// all (the app stopped before writing it). A list that is there but can't be read now is left for the next
    /// launch. `done` runs on the main actor, only when a pin was kept; with nothing kept this does no more than find
    /// that the list isn't there.
    func load(_ done: @escaping @MainActor @Sendable (Manifest, [UUID: CGImage], [UUID: Data]) -> Void) {
        queue.async { [self] in
            guard let (manifest, pictures, onBackground) = read() else { return }
            Task { @MainActor in done(manifest, pictures, onBackground) }
        }
    }

    /// What `load` reads, read now, for tests.
    func loadNow() -> (Manifest, [UUID: CGImage], [UUID: Data])? {
        queue.sync { read() }
    }

    /// Waits for every read and write asked for so far.
    func finish() {
        queue.sync {}
    }

    /// On the queue: the list, its pictures, and the captures on their backgrounds kept beside them; nil when no pin was
    /// kept.
    private func read() -> (Manifest, [UUID: CGImage], [UUID: Data])? {
        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch CocoaError.fileReadNoSuchFile {
            try? FileManager.default.removeItem(at: folder)
            return nil
        } catch {
            Log.app.error("Could not read the kept pins: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard var manifest = try? JSONDecoder.records.decode(Manifest.self, from: data) else {
            Log.app.error("Could not read the kept pins")
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        var pictures: [UUID: CGImage] = [:], onBackground: [UUID: Data] = [:]
        manifest.pins.removeAll { record in
            guard case .picture = record.content else { return false }
            guard let source = CGImageSourceCreateWithURL(pictureURL(record.id, revision: record.imageRevision) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return true }
            pictures[record.id] = image
            onBackground[record.id] = try? Data(contentsOf: backgroundURL(record.id))
            return false
        }
        removeUnreferencedPictures(in: manifest)
        return manifest.pins.isEmpty ? nil : (manifest, pictures, onBackground)
    }

    private func removeUnreferencedPictures(in manifest: Manifest) {
        let named = Set(manifest.pins.flatMap { [pictureURL($0.id, revision: $0.imageRevision).lastPathComponent, backgroundURL($0.id).lastPathComponent] })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for file in files where file.hasSuffix(".png") && !named.contains(file) {
            try? FileManager.default.removeItem(at: folder.appending(path: file))
        }
    }
}

@MainActor
extension PinArchive.Record {
    /// A pin as it is kept, with its window's place, zoom, opacity, and lock. A color whose color space has no name to keep
    /// it by (a profile of its own) is kept as it looks, in extended sRGB; nil when it can't be.
    init?(
        _ pin: PinController.Pin, frame: CGRect, zoom: CGFloat, opacity: CGFloat, locked: Bool,
        shadowOverride: Bool? = nil, borderOverride: Bool? = nil, isTransformed: Bool? = nil
    ) {
        let content: Content
        switch pin.content {
        case .image(_, let scale):
            content = .picture(scale: scale)
        case .text(let text):
            content = .text(text)
        case .color(let color):
            let named = color.original.colorSpace?.name == nil
                ? CGColorSpace(name: CGColorSpace.extendedSRGB).flatMap { color.original.converted(to: $0, intent: .defaultIntent, options: nil) }
                : color.original
            guard let named, let space = named.colorSpace?.name as String?, let components = named.components else { return nil }
            content = .color(space: space, components: components)
        }
        self.init(
            id: pin.id, content: content, origin: pin.origin, frame: frame, zoom: zoom, opacity: opacity, locked: locked,
            pinnedAt: pin.pinnedAt.timeIntervalSinceReferenceDate, requiresBackground: pin.requiresBackground,
            shadowOverride: shadowOverride, borderOverride: borderOverride, isTransformed: isTransformed, imageRevision: pin.imageRevision,
            output: pin.output, clipboardFormat: pin.clipboardFormat
        )
    }

    /// The pin as it was kept, with its picture when it is one and its capture on its background when it has one; nil when
    /// it can't be made. It was pinned when it was, so a capture changed since, before the app quit, still holds a picture
    /// other than the pin's; one from a list kept before pins kept that is taken as pinned before its capture's every
    /// change, and hands over its own picture.
    func pin(picture: CGImage?, onBackground: Data? = nil) -> PinController.Pin? {
        guard let content = pinContent(picture: picture) else { return nil }
        let pinnedAt = pinnedAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? .distantPast
        return PinController.Pin(
            id: id, content: content, origin: origin, pinnedAt: pinnedAt, onBackground: onBackground,
            requiresBackground: requiresBackground ?? (onBackground != nil),
            imageRevision: imageRevision ?? (picture == nil ? 0 : UInt64.random(in: (1 << 63)...UInt64.max)),
            output: output, clipboardFormat: clipboardFormat
        )
    }

    /// What the pin shows, made again, with its picture when it is one; nil when it can't be.
    func pinContent(picture: CGImage?) -> PinController.Content? {
        switch content {
        case .picture(let scale):
            return picture.map { .image($0, scale: scale) }
        case .text(let text):
            return .text(text)
        case .color(let space, let components):
            guard let colorSpace = CGColorSpace(name: space as CFString), components.count == colorSpace.numberOfComponents + 1,
                  let color = CGColor(colorSpace: colorSpace, components: components)
            else { return nil }
            return PinColor(color).map { .color($0) }
        }
    }
}
