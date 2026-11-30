import AppKit
import ImageIO
import OMSCore
import UniformTypeIdentifiers

/// A drag source that hands on a whole capture as it is, as the editor's drag-out handle does: never a picture to
/// combine into a capture, in its own editor's canvas or any other.
protocol CaptureDragSource: AnyObject {}

/// A picture coming in to be combined: its name in the picture store, its size in pixels, and its
/// pixels per point.
struct IncomingPicture {
    let name: String
    let pixelSize: CGSize
    let scale: CGFloat

    /// Whether a pasteboard offers pictures, without reading them.
    static func isOffered(by pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: imageFileOptions)
            || pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    private static let imageFileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true,
        .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]

    /// The pictures a pasteboard offers, kept in the picture store: image files, or else image data.
    static func keep(from pasteboard: NSPasteboard, in store: PictureStore = .shared) -> [IncomingPicture] {
        var names: [String] = []
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: imageFileOptions) as? [URL] ?? []
        for url in urls {
            if let name = try? store.add(url, prefix: PictureStore.importedPrefix) { names.append(name) }
        }
        if names.isEmpty, let data = pasteboard.data(forType: .png) {
            if let name = try? store.add(data, fileExtension: "png", prefix: PictureStore.importedPrefix) { names.append(name) }
        } else if names.isEmpty, let data = pasteboard.data(forType: .tiff),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            // Kept as PNG: pasteboard TIFF is uncompressed.
            if let name = try? store.add(image, prefix: PictureStore.importedPrefix) { names.append(name) }
        }
        return describe(names, in: store)
    }

    /// Picture files, kept in the picture store.
    static func keep(_ urls: [URL], in store: PictureStore = .shared) -> [IncomingPicture] {
        describe(urls.compactMap { try? store.add($0, prefix: PictureStore.importedPrefix) }, in: store)
    }

    private static func describe(_ names: [String], in store: PictureStore) -> [IncomingPicture] {
        names.compactMap { name in
            guard let size = store.pixelSize(named: name) else { return nil }
            return IncomingPicture(name: name, pixelSize: size, scale: resolution(of: store.url(named: name)) ?? 0)
        }
    }

    /// Pixels per point a picture records, or nil when it records none (72 dpi).
    private static func resolution(of url: URL) -> CGFloat? {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let pixelsPerPoint = ImageLoader.pixelsPerPoint(of: source)
        else { return nil }
        return CGFloat(pixelsPerPoint)
    }
}
