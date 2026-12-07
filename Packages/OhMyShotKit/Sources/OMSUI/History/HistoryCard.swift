import AppKit
import Foundation
import OMSCore
import OMSDesign
import SwiftUI

struct HistoryCard: View {
    let item: HistoryItem
    let model: HistoryModel
    let isSelected: Bool
    var onFocusGrid: () -> Void = {}
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                // The picture fills the card and is cropped to it, like a photo grid; the clear base keeps
                // the picture's own size out of the layout.
                Color.clear
                    .background(.background.secondary)
                    .overlay {
                        if let thumbnail = model.thumbnails[item.id] {
                            Image(decorative: thumbnail, scale: 2)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                if item.kind == .recording {
                    recordingBadge
                }
                if hovering {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .fill(.black.opacity(0.28))
                    hoverActions
                }
                if item.isFavorite || (hovering && model.canFavorite) {
                    favoriteControl
                }
            }
            .frame(height: 150)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Theme.Radius.card + 4, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(-5)
                }
            }
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            // The scrim and the buttons fade as a Quick Access card's do.
            .onHover { inside in
                withAnimation(reduceMotion ? nil : .easeOut(duration: Theme.Motion.fade)) { hovering = inside }
            }
            // Dragged out as the file, as from a Quick Access card: copied wherever it lands, never moved out
            // of the history. A card in the selection takes the whole selection with it (the grid's drag container).
            .modifier(HistoryCardDraggableModifier(itemID: item.id, model: model))
            // Opens the capture in the annotation editor, a recording in the recording window, as in CleanShot;
            // Return and the hover button restore it to Quick Access.
            .onTapGesture(count: 2) {
                onFocusGrid()
                model.actions.annotate(item)
            }
            .simultaneousGesture(TapGesture().onEnded {
                onFocusGrid()
                model.click(item.id, modifiers: NSEvent.modifierFlags)
            })
            .task { await model.loadThumbnail(for: item) }
            .onAppear { model.thumbnails.setVisible(item.id, true) }
            .onDisappear { model.thumbnails.setVisible(item.id, false) }

            VStack(alignment: .leading, spacing: 2) {
                if let uploadFailure {
                    Label(String(localized: "Upload failed", bundle: .module), systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                        .help(uploadFailure)
                }
                Text(item.createdAt, format: .relative(presentation: .named))
                    .font(.callout.weight(.medium))
                if let excerpt {
                    // What the search found, in the line it was found in.
                    Text(Self.attributed(excerpt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text(verbatim: "\(item.pixelWidth) × \(item.pixelHeight)" + (item.appName.map { "  ·  \($0)" } ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .contextMenu { menu }
        .task(id: model.searchResultRevision) { await model.loadExcerpt(for: item.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // VoiceOver's press does what a double-click does.
        .accessibilityAction { model.actions.annotate(item) }
        .accessibilityAction(named: Text("Restore", bundle: .module)) { model.actions.restore(item) }
        .accessibilityAction(named: Text("Copy", bundle: .module)) { model.copy([item]) }
        .accessibilityAction(named: Text("Save", bundle: .module)) { model.actions.save(item) }
        .accessibilityAction(named: Text("Save As…", bundle: .module)) { model.actions.saveAs(item) }
        .accessibilityAction(named: Text("Quick Look", bundle: .module)) { model.quickLook(item) }
        .accessibilityAction(named: favoriteTitle) { model.toggleFavorite([item]) }
        .accessibilityActions {
            if item.kind == .screenshot {
                Button { model.actions.annotate(item) } label: { Text("Annotate", bundle: .module) }
                Button { model.actions.recognizeText(item) } label: { Text("Recognize Text", bundle: .module) }
                Button { model.copyText(item) } label: { Text("Copy Text", bundle: .module) }
                if let translate = model.resolvedTranslate {
                    Button { translate(item) } label: { Text("Translate", bundle: .module) }
                }
                Button { model.actions.pin(item) } label: { Text("Pin to Screen", bundle: .module) }
                Button { model.print(item) } label: { Text("Print", bundle: .module) }
            }
            Button { share() } label: { Text("Share", bundle: .module) }
            if EmailSharing.canSendRecently(model.store.fileURL(for: item)) {
                Button { if let file = model.fileToHandOver(item) { EmailSharing.send(file) } } label: { Text("Send by Email", bundle: .module) }
            }
            ForEach(Array(sharingEntries.enumerated()), id: \.offset) { _, entry in
                if case .uploadTo(let targets) = entry {
                    ForEach(targets) { target in
                        Button { model.actions.sharing.upload(item, target.id) } label: { Text(SharingEntry.uploadTitle(to: target)) }
                    }
                } else {
                    Button { run(entry) } label: { Text(entry.actionTitle) }
                }
            }
        }
        .accessibilityAction(named: Text(verbatim: model.deletion.action)) { model.requestTrash([item]) }
    }

    private var uploadFailure: String? {
        if case .failed(let message)? = model.actions.sharing.uploadCenter?.status(for: item.id) { return message }
        return nil
    }

    var sharingEntries: [SharingEntry] {
        let sharing = model.actions.sharing
        let state: UploadState = switch sharing.uploadCenter?.status(for: item.id) {
        case .failed: .failed
        case .uploading: .uploading
        case .finished, nil: sharing.isUploading(item) ? .uploading : .idle
        }
        return sharing.menu().entries(state: state, hasLink: sharing.hasLink(item), canDelete: sharing.canDeleteFromStorage(item))
            .filter { $0 != .retryUpload || sharing.uploadCenter?.canRetry(captureID: item.id) == true }
    }

    /// Does what an upload entry of the menu or VoiceOver says.
    func run(_ entry: SharingEntry) {
        let sharing = model.actions.sharing
        switch entry {
        case .cancelUpload: sharing.cancel(item)
        case .upload: sharing.upload(item, nil)
        case .copyLink: sharing.copyLink(item)
        case .deleteFromStorage: sharing.deleteFromStorage(item)
        case .retryUpload: retryUpload(using: sharing)
        case .copyError:
            guard let uploadFailure else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(uploadFailure, forType: .string)
        case .uploadTo: break
        }
    }

    private func retryUpload(using sharing: HistoryActions.Sharing) {
        if let retry = sharing.retry { retry(item) }
        else { _ = sharing.uploadCenter?.retry(captureID: item.id) }
    }

    /// The system share sheet over the window, with the whole selection when the capture is in it, as a drag takes, else
    /// the capture alone; nothing when one of their copies could not be made. It opens where the pointer was when the
    /// menu's Share… was chosen, else (for VoiceOver) in the middle, once the copies are made. Not a `ShareLink`, which
    /// needs its files before the menu opens, so every capture's copy would be made then.
    private func share(atPointer: Bool = false) {
        guard let window = model.window ?? NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { return }
        var anchor = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        if atPointer {
            let pointer = view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            if view.bounds.contains(pointer) { anchor = pointer }
        }
        let model = model, id = item.id
        Task {
            let files = await model.filesToShare(from: id)
            guard !files.isEmpty, view.window != nil else { return }
            NSSharingServicePicker(items: files).show(relativeTo: CGRect(x: anchor.x, y: anchor.y, width: 1, height: 1), of: view, preferredEdge: .minY)
        }
    }

    private var excerpt: HistorySearch.Excerpt? {
        model.matches?[item.id]?.excerpt
    }

    /// The excerpt with what was found in label ink and semibold, the rest left to the line's secondary ink.
    static func attributed(_ excerpt: HistorySearch.Excerpt) -> AttributedString {
        var found = AttributedString(excerpt.found)
        found.foregroundColor = .primary
        found.font = .caption.weight(.semibold)
        return AttributedString((excerpt.continuesBefore ? "…" : "") + excerpt.before) + found + AttributedString(excerpt.after)
    }

    /// When it was taken, whether it is a favorite, and what the search found in it.
    private var accessibilityValue: Text {
        let taken = Text(item.createdAt, format: .relative(presentation: .named))
        let time = item.isFavorite ? Text("\(taken), Favorite", bundle: .module) : taken
        let detail = excerpt.map { Text("\(time), \($0.before + $0.found + $0.after)", bundle: .module) } ?? time
        guard let uploadFailure else { return detail }
        let error = String(localized: "Upload failed. \(uploadFailure)", bundle: .module)
        return Text("\(detail), \(error)", bundle: .module)
    }

    /// Add to Favorites, or Remove from Favorites for a capture that is one, for its menu and VoiceOver alike.
    private var favoriteTitle: Text {
        item.isFavorite ? Text("Remove from Favorites", bundle: .module) : Text("Add to Favorites", bundle: .module)
    }

    /// A star in the top-right corner of a favorite, becoming a clickable toggle button on hover when History is on.
    @ViewBuilder private var favoriteControl: some View {
        Group {
            if hovering && model.canFavorite {
                Button {
                    model.toggleFavorite([item])
                } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(item.isFavorite ? Color.yellow : Color.primary)
                        .frame(width: 16, height: 16)
                }
                .subtleGlassButtonStyle()
                .help(favoriteTitle)
                .accessibilityLabel(favoriteTitle)
            } else {
                Image(systemName: "star.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(nsColor: dark ? NSColor(white: 1, alpha: 0.92) : NSColor(white: 0, alpha: 0.85)))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color(cgColor: Theme.Material.capsuleFill(dark: dark))))
                    .overlay {
                        Circle().strokeBorder(Color(cgColor: Theme.Material.edge(dark: dark, contrast: increasedContrast)), lineWidth: Theme.Material.edgeWidth(contrast: increasedContrast))
                    }
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                    .accessibilityHidden(true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private var isStudio: Bool {
        item.kind == .recording && model.store.hasStudioProject(item)
    }

    /// What it is, the app it was taken in, as the card's caption shows, and its size.
    private var accessibilityLabel: Text {
        let (width, height) = (item.pixelWidth, item.pixelHeight)
        guard let app = item.appName else {
            return switch item.media {
            case .screenshot: Text("Screenshot, \(width) by \(height) pixels", bundle: .module)
            case .movie:
                isStudio
                    ? Text("Studio recording, \(width) by \(height) pixels", bundle: .module)
                    : Text("Recording, \(width) by \(height) pixels", bundle: .module)
            case .gif: Text("GIF, \(width) by \(height) pixels", bundle: .module)
            }
        }
        return switch item.media {
        case .screenshot: Text("Screenshot from \(app), \(width) by \(height) pixels", bundle: .module)
        case .movie:
            isStudio
                ? Text("Studio recording from \(app), \(width) by \(height) pixels", bundle: .module)
                : Text("Recording from \(app), \(width) by \(height) pixels", bundle: .module)
        case .gif: Text("GIF from \(app), \(width) by \(height) pixels", bundle: .module)
        }
    }

    private var dark: Bool { colorScheme == .dark }
    private var increasedContrast: Bool { contrast == .increased }

    /// A small play badge in the corner, "Studio" for a Studio recording, or "GIF" for a GIF, with the length when known.
    private var recordingBadge: some View {
        HStack(spacing: 4) {
            if item.media == .gif {
                Text(verbatim: "GIF")
            } else if isStudio {
                Image(systemName: "wand.and.sparkles")
                Text(CaptureMedia.studioBadgeTitle)
            } else {
                Image(systemName: "play.fill")
            }
            if let duration = item.duration {
                Text(Duration.seconds(duration), format: .time(pattern: .minuteSecond))
                    .monospacedDigit()
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color(nsColor: dark ? NSColor(white: 1, alpha: 0.92) : NSColor(white: 0, alpha: 0.85)))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        // The reading capsule's materials, as a Quick Access card's length badge (BadgeMaterial).
        .background(Capsule().fill(Color(cgColor: Theme.Material.capsuleFill(dark: dark))))
        .overlay {
            Capsule().strokeBorder(Color(cgColor: Theme.Material.edge(dark: dark, contrast: increasedContrast)), lineWidth: Theme.Material.edgeWidth(contrast: increasedContrast))
        }
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private var hoverActions: some View {
        VStack(spacing: 10) {
            Button {
                model.actions.restore(item)
            } label: {
                Label {
                    Text("Restore", bundle: .module)
                } icon: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .font(.callout.weight(.semibold))
            }
            .prominentGlassButtonStyle()
            .controlSize(.large)
            // Where it goes: the word alone reads as Undo, or as back from the Trash.
            .help(Text("Show as a Quick Access card again (Return)", bundle: .module))

            HStack(spacing: 6) {
                let justCopied = model.copyFeedback?.itemIDs.contains(item.id) == true && model.copyFeedback?.kind == .capture
                iconButton(
                    justCopied ? "checkmark" : "doc.on.doc",
                    justCopied ? Text("Copied", bundle: .module) : Text("Copy", bundle: .module),
                    tint: justCopied ? .green : nil
                ) { model.copy([item]) }
                iconButton("square.and.arrow.down", Text("Save", bundle: .module)) { model.actions.save(item) }
                iconButton("folder", Text("Show Original in Finder", bundle: .module)) { model.actions.reveal(item) }
                iconButton(model.deletion.symbol, Text(verbatim: model.deletion.action)) { model.requestTrash([item]) }
            }
        }
    }

    private func iconButton(_ symbol: String, _ label: Text, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let tint {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: symbol)
                    .frame(width: 16, height: 16)
            }
        }
        .subtleGlassButtonStyle()
        .help(label)
        .accessibilityLabel(label)
    }

    /// A menu row wearing the symbol the Quick Access card's menu gives the same command.
    private func menuRow(_ title: Text, _ symbol: String) -> some View {
        Label { title } icon: { Image(systemName: symbol) }
    }

    @ViewBuilder private var menu: some View {
        let targets = model.itemsActedOn(from: item)
        let multiple = targets.count > 1
        Button { targets.forEach(model.actions.restore) } label: {
            menuRow(multiple ? Text("Restore \(targets.count) Captures", bundle: .module) : Text("Restore", bundle: .module), "arrow.uturn.backward")
        }
        .keyboardShortcut(.return, modifiers: [])
        Button { model.copy(targets) } label: {
            menuRow(multiple ? Text("Copy \(targets.count) Captures", bundle: .module) : Text("Copy", bundle: .module), "doc.on.doc")
        }
        .keyboardShortcut("c")
        Button { targets.forEach(model.actions.save) } label: {
            menuRow(multiple ? Text("Save \(targets.count) Captures", bundle: .module) : Text("Save", bundle: .module), "square.and.arrow.down")
        }
        .keyboardShortcut("s")
        if !multiple {
            Button { model.actions.saveAs(item) } label: { menuRow(Text("Save As…", bundle: .module), "square.and.arrow.down.on.square") }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }
        // Every capture selected when this is one of them; with History off, dimmed, and why under it.
        let allFavorited = targets.allSatisfy(\.isFavorite)
        Button { model.toggleFavorite(targets) } label: {
            Label {
                if multiple {
                    allFavorited
                        ? Text("Remove \(targets.count) from Favorites", bundle: .module)
                        : Text("Add \(targets.count) to Favorites", bundle: .module)
                } else {
                    allFavorited
                        ? Text("Remove from Favorites", bundle: .module)
                        : Text("Add to Favorites", bundle: .module)
                }
            } icon: {
                Image(systemName: allFavorited ? "star.slash" : "star")
            }
        }
        .keyboardShortcut(".", modifiers: [])
        .disabled(!model.canFavorite)
        if !model.canFavorite {
            Text(HistoryModel.favoritesNeedHistory)
        }
        Divider()
        // In the Quick Access card's order: the editor, the default app, then Quick Look.
        Button { targets.forEach(model.actions.annotate) } label: {
            Label {
                if multiple {
                    targets.allSatisfy({ $0.kind == .screenshot })
                        ? Text("Annotate \(targets.count) Captures…", bundle: .module)
                        : Text("Open \(targets.count) in Editor…", bundle: .module)
                } else {
                    Text(item.media.openMenuTitle(isStudio: isStudio))
                }
            } icon: {
                Image(systemName: multiple ? "pencil.and.scribble" : item.media.openSymbolName(isStudio: isStudio))
            }
        }
        .keyboardShortcut("e")
        Button { targets.forEach(model.actions.open) } label: {
            menuRow(multiple ? Text("Open \(targets.count) Captures", bundle: .module) : Text("Open", bundle: .module), "arrow.up.forward.app")
        }
        .keyboardShortcut("o")
        if !multiple {
            Button { model.quickLook(item) } label: { menuRow(Text("Quick Look", bundle: .module), "eye") }
                .keyboardShortcut(.space, modifiers: [])
            if item.kind == .screenshot {
                Button { model.actions.recognizeText(item) } label: { menuRow(Text("Recognize Text…", bundle: .module), "text.viewfinder") }
                Button { model.copyText(item) } label: { menuRow(Text("Copy Text", bundle: .module), "doc.plaintext") }
                if let translate = model.resolvedTranslate {
                    Button { translate(item) } label: { menuRow(Text("Translate…", bundle: .module), "translate") }
                }
                Button { model.actions.pin(item) } label: { menuRow(Text("Pin to Screen", bundle: .module), "pin") }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button { model.print(item) } label: { menuRow(Text("Print…", bundle: .module), "printer") }
                    .keyboardShortcut("p")
            }
        }
        let collage = model.collageItems(from: item), pdf = model.pdfItems(from: item)
        if !collage.isEmpty {
            Button { model.actions.combine(collage) } label: { menuRow(Text("Combine \(collage.count) into Collage…", bundle: .module), "rectangle.grid.2x2") }
        }
        if !pdf.isEmpty {
            Button { model.actions.exportPDF(pdf, model.window) } label: {
                menuRow(pdf.count == 1 ? Text("Export as PDF…", bundle: .module) : Text("Export \(pdf.count) as PDF…", bundle: .module), "doc.richtext")
            }
        }
        if !multiple {
            Button { model.actions.reveal(item) } label: { menuRow(Text("Show Original in Finder", bundle: .module), "folder") }
        }
        Divider()
        Button { share(atPointer: true) } label: {
            menuRow(multiple ? Text("Share \(targets.count) Captures…", bundle: .module) : Text("Share…", bundle: .module), "square.and.arrow.up")
        }
        if !multiple {
            if EmailSharing.canSendRecently(model.store.fileURL(for: item)) {
                Button { if let file = model.fileToHandOver(item) { EmailSharing.send(file) } } label: { menuRow(Text("Send by Email", bundle: .module), "envelope") }
            }
            ForEach(Array(sharingEntries.enumerated()), id: \.offset) { _, entry in
                if case .uploadTo(let targets) = entry {
                    Menu {
                        ForEach(targets) { target in
                            Button { model.actions.sharing.upload(item, target.id) } label: {
                                if target.isDefault { Label(target.name, systemImage: "checkmark") } else { Text(target.name) }
                            }
                        }
                    } label: {
                        Label(entry.menuTitle, systemImage: entry.symbolName)
                    }
                } else {
                    Button { run(entry) } label: { Label(entry.menuTitle, systemImage: entry.symbolName) }
                }
            }
        }
        Divider()
        Button(role: .destructive) { model.requestTrash(targets) } label: {
            let deletion = model.deletion
            menuRow(multiple
                ? (deletion.immediately ? Text("Delete \(targets.count)", bundle: .module) : Text("Move \(targets.count) to Trash", bundle: .module))
                : Text(verbatim: deletion.action), deletion.symbol)
        }
        .keyboardShortcut(.delete)
    }
}

private struct HistoryCardDraggableModifier: ViewModifier {
    let itemID: UUID
    let model: HistoryModel

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .draggable(containerItemID: itemID)
                .dragConfiguration(DragConfiguration(operationsOutsideApp: .init(allowCopy: true, allowMove: false, allowDelete: false)))
        } else {
            content.onDrag {
                guard let url = model.filesToHandOver(from: itemID).first?.url else { return NSItemProvider() }
                return NSItemProvider(object: url as NSURL)
            }
        }
    }
}
