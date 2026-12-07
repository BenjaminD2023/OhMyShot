import AppKit
import AVFoundation
import AVKit
import CoreImage
import OMSDesign
import Observation
import OMSCore
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// One-off GIF export overrides chosen from the recording window's Make GIF popover.
public struct GIFExportOptions: Equatable, Sendable {
    public var framesPerSecond: Int
    /// Scale relative to the recording's on-screen 1× display size (`1.0`, `0.75`, `0.5`).
    public var scale: Double

    public init(framesPerSecond: Int = 15, scale: Double = 1.0) {
        self.framesPerSecond = min(max(framesPerSecond, 5), 50)
        self.scale = min(max(scale, 0.25), 1.0)
    }
}

/// What the recording window changes in a recording before it is kept again.
public struct RecordingEdit: Equatable, Sendable {
    /// The part kept, in the movie's time; nil keeps all of it.
    public var timeRange: CMTimeRange?
    /// Whether the sound stays.
    public var keepsAudio: Bool
    /// The size against the recording's own, at most 1.
    public var scale: Double
    /// How loud the sound that stays is against the recording's own, at most 1.
    public var volume: Double
    /// How closely the picture is encoded when it is encoded again.
    public var quality: RecordingQuality
    /// Non-destructive color adjustments and image filters to bake into the kept movie or GIF.
    public var adjustments: MediaColorAdjustments
    /// One-off GIF export overrides chosen from the recording window's Make GIF popover.
    public var gifOptions: GIFExportOptions?

    public init(
        timeRange: CMTimeRange? = nil, keepsAudio: Bool = true, scale: Double = 1, volume: Double = 1,
        quality: RecordingQuality = .medium, adjustments: MediaColorAdjustments = .identity, gifOptions: GIFExportOptions? = nil
    ) {
        self.timeRange = timeRange
        self.keepsAudio = keepsAudio
        self.scale = scale
        self.volume = volume
        self.quality = quality
        self.adjustments = adjustments
        self.gifOptions = gifOptions
    }

    /// Whether the recording is left as it was made: nothing trimmed, silenced, quieted, made smaller,
    /// given another quality, or color-adjusted.
    public var isNone: Bool {
        timeRange == nil && keepsAudio && scale >= 1 && RecordingVolume.isFull(volume) && quality == .medium && adjustments.isIdentity
    }
}

/// The recording window: plays a kept recording and makes the few edits a recording needs before it goes
/// out. Trim takes QuickTime's trimming bar; the toolbar leaves the sound out or makes it quieter, makes the
/// movie smaller or changes its quality, makes a GIF of it, and saves or copies it. A GIF only plays here.
///
/// Edits are kept in the recording itself when it leaves the window (copied, saved) and when the window
/// closes, as the annotation editor keeps marks; the recording as it was made stays beside it, and Revert to
/// Original in Save's menu brings it back.
public final class RecordingWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    /// Whether the window is editing an OhMyShot recording or simply playing an external video file.
    public enum Mode: Equatable, Sendable {
        /// OhMyShot recording editor: trimming, sound/volume, resize, quality, Make GIF, Save, and Copy,
        /// persisting edits back into Capture History on close.
        case recordingEditor
        /// Standalone video player for external files opened directly from disk: clean playback UI with live
        /// non-destructive Color & Filters and Movie Inspector; never modifies the source file or saves on close.
        case player
    }

    public struct Actions {
        /// Makes the recording with `edit` and keeps it in place of the recording, the recording as it was made
        /// kept beside it; returns the file that now holds it. Reports progress (0…1) when available.
        public var keep: (RecordingEdit, @escaping @Sendable (Double) -> Void) async throws -> URL
        /// Puts the recording back as it was made; returns its file.
        public var revert: () async throws -> URL
        /// Makes a GIF of the recording with `edit`, kept as a capture of its own, with a card. Reports progress (0…1).
        public var makeGIF: (RecordingEdit, @escaping @Sendable (Double) -> Void) async throws -> Void
        /// Saves a copy of the file to the export location; returns where it went.
        public var save: (URL) -> URL?
        /// Puts the file on the clipboard.
        public var copy: (URL) -> Void
        /// Exports a copy of the movie with `edit` directly to `destination` without mutating the source file.
        public var exportCopy: ((RecordingEdit, URL, @escaping @Sendable (Double) -> Void) async throws -> Void)?

        public init(
            keep: @escaping (RecordingEdit, @escaping @Sendable (Double) -> Void) async throws -> URL,
            revert: @escaping () async throws -> URL,
            makeGIF: @escaping (RecordingEdit, @escaping @Sendable (Double) -> Void) async throws -> Void,
            save: @escaping (URL) -> URL?,
            copy: @escaping (URL) -> Void,
            exportCopy: ((RecordingEdit, URL, @escaping @Sendable (Double) -> Void) async throws -> Void)? = nil
        ) {
            self.keep = keep
            self.revert = revert
            self.makeGIF = makeGIF
            self.save = save
            self.copy = copy
            self.exportCopy = exportCopy
        }

        public init(
            keep: @escaping (RecordingEdit) async throws -> URL,
            revert: @escaping () async throws -> URL,
            makeGIF: @escaping (RecordingEdit) async throws -> Void,
            save: @escaping (URL) -> URL?,
            copy: @escaping (URL) -> Void,
            exportCopy: ((RecordingEdit, URL, @escaping @Sendable (Double) -> Void) async throws -> Void)? = nil
        ) {
            self.init(
                keep: { edit, _ in try await keep(edit) },
                revert: revert,
                makeGIF: { edit, _ in try await makeGIF(edit) },
                save: save,
                copy: copy,
                exportCopy: exportCopy
            )
        }
    }

    public let mode: Mode
    public var onClose: (() -> Void)?
    public var onSaved: ((URL, Bool) -> Void)?
    /// The recording's file in the history, or the external video file on disk in `.player` mode.
    public private(set) var fileURL: URL

    private let model = RecordingWindowModel()
    private let actions: Actions
    private let playerView = AVPlayerView()
    private let gifView = NSImageView()
    private var windowLease: ActiveResources.Lease?
    private var closeCompletions: [(Bool) -> Void] = []
    private var preparingToClose: Task<Void, Never>?
    /// Says by the pointer why the window stays open, held long enough to read.
    private lazy var closeNotice = CopiedHUD(minimumHold: .milliseconds(2500))
    private var didClose = false
    private var keepFailure: (any Error)?
    var confirmDiscard: @MainActor (NSWindow, any Error) async -> Bool = { window, error in
        if !window.isVisible {
            window.makeKeyAndOrderFront(nil)
            AppActivation.bringForward(window)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The edited recording couldn’t be kept", bundle: .module)
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "Keep Editing", bundle: .module))
        alert.addButton(withTitle: String(localized: "Discard Edits", bundle: .module)).hasDestructiveAction = true
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
    }
    /// The edits being kept now, which a second keep waits for.
    private var keeping: Task<URL?, Never>?
    /// An in-flight Make GIF export task, cancellable from the overlay.
    private var makingGIFTask: Task<Void, Never>?
    /// An in-flight Export Copy task in `.player` mode, cancellable from the overlay.
    private var exportingCopyTask: Task<Void, Never>?
    private var contentRevision = 0
    /// The audio tracks of the movie being played, which the volume is previewed on.
    private var audioTracks: [AVAssetTrack] = []
    private let sourcePath: String?
    private let appName: String?
    private nonisolated final class LiveAdjustmentsBox: Sendable {
        private let state = Mutex<MediaColorAdjustments>(.identity)
        var current: MediaColorAdjustments {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    private var inspectorLoadTask: Task<Void, Never>?
    private var filterThumbnailsTask: Task<Void, Never>?
    private var previewCompositionTask: Task<Void, Never>?
    private var hasAttachedColorComposition = false
    private let liveAdjustments = LiveAdjustmentsBox()
    private var playbackTimeObserver: Any?
    private var playbackRateObservation: NSKeyValueObservation?
    static let inspectorWidth: CGFloat = 290

    /// - Parameters:
    ///   - fileURL: the recording's file in the history: a movie, or a GIF.
    ///   - pixelsPerPoint: the recorded display's, so the window shows the recording as large as it was on
    ///     screen; nil for a Retina display's.
    ///   - hasOriginal: whether it was edited before, so Revert to Original has something to bring back.
    ///   - defaultGIFFrameRate: initial frame rate preselected in the Make GIF popover (defaults to 15 fps).
    ///   - sourcePath: original file path on disk when opened from an external file.
    ///   - appName: frontmost app recorded when created by OhMyShot.
    public init(
        fileURL: URL, title: String, pixelWidth: Int, pixelHeight: Int, pixelsPerPoint: Double?, hasOriginal: Bool,
        defaultGIFFrameRate: Int = 15, sourcePath: String? = nil, appName: String? = nil,
        mode: Mode = .recordingEditor, actions: Actions
    ) {
        self.mode = mode
        self.fileURL = fileURL
        self.sourcePath = sourcePath
        self.appName = appName
        self.actions = actions
        let isGIF = CaptureMedia(recordingAt: fileURL) == .gif
        // A GIF is made as large as things were on screen already.
        let scale = isGIF ? 1 : max(pixelsPerPoint ?? 1, 1)
        let minimumWidth = Self.minimumWidth(isGIF: isGIF, mode: mode)
        let size = Self.preferredSize(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale, minimumWidth: minimumWidth)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = title
        if mode == .player {
            window.representedURL = fileURL
        }
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: minimumWidth, height: 360)
        super.init(window: window)
        model.controller = self
        model.mode = mode
        model.isGIF = isGIF
        model.pixelWidth = pixelWidth
        model.pixelHeight = pixelHeight
        model.pixelsPerPoint = max(pixelsPerPoint ?? 1, 1)
        let clampedFPS = min(max(defaultGIFFrameRate, 5), 50)
        model.defaultGIFFrameRate = clampedFPS
        model.gifFrameRate = clampedFPS
        model.canRevert = hasOriginal
        model.playback.displaySizeText = model.dimensions(1)

        let content: NSView
        if isGIF {
            gifView.imageScaling = .scaleProportionallyDown
            gifView.animates = true
            gifView.image = NSImage(contentsOf: fileURL)
            gifView.setAccessibilityLabel(String(localized: "GIF", bundle: .module))
            content = gifView
        } else {
            playerView.controlsStyle = .inline
            playerView.showsFullScreenToggleButton = true
            playerView.player = AVPlayer(url: fileURL)
            content = playerView
        }
        let hosting = NSHostingController(rootView: RecordingWindowView(model: model, content: content))
        hosting.sceneBridgingOptions = [.toolbars]
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(size)
        window.center()
        window.delegate = self
        if !isGIF, mode == .recordingEditor { loadAudio() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The window's toolbar, over the top of its content.
    private static let toolbarHeight: CGFloat = 52

    /// The narrowest the window goes: a recording's toolbar (Trim, Sound, Volume, Size, Quality, Make GIF, Save,
    /// and Copy) is laid out whole from here, as the editor's is at its minimum, rather than spilling into the
    /// overflow menu; a GIF's, or the standalone video player's compact toolbar, needs less.
    static func minimumWidth(isGIF: Bool, mode: Mode = .recordingEditor) -> CGFloat {
        switch mode {
        case .player: 480
        case .recordingEditor: isGIF ? 560 : 760
        }
    }

    /// The recording as large as it was on screen under the toolbar (the player's controls float over the
    /// movie), within most of the screen; no smaller than the toolbar needs.
    private static func preferredSize(pixelWidth: Int, pixelHeight: Int, scale: Double, minimumWidth: CGFloat) -> CGSize {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let movie = CGSize(width: max(CGFloat(Double(pixelWidth) / scale), 1), height: max(CGFloat(Double(pixelHeight) / scale), 1))
        let fit = min(1, visible.width * 0.85 / movie.width, (visible.height * 0.85 - toolbarHeight) / movie.height)
        return CGSize(width: max((movie.width * fit).rounded(), minimumWidth), height: max((movie.height * fit).rounded(), 300) + toolbarHeight)
    }

    public func show() {
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        showWindow(nil)
        AppActivation.bringForward(window)
        window?.makeFirstResponder(model.isGIF ? gifView : playerView)
    }

    private func loadAudio() {
        guard let item = playerView.player?.currentItem else { return }
        Task { [weak self] in
            let tracks = (try? await item.asset.loadTracks(withMediaType: .audio)) ?? []
            // Not for a movie already replaced by another.
            guard let self, playerView.player?.currentItem === item else { return }
            audioTracks = tracks
            model.hasAudio = !tracks.isEmpty
            previewVolume()
        }
    }

    // MARK: Window

    /// Whether closing would keep edits: only in recording-editor mode when something is trimmed, silenced,
    /// quieted, made smaller, given another quality, or color-adjusted. Standalone playback never saves on close.
    public var hasUnkeptEdits: Bool {
        mode == .recordingEditor && !model.isGIF && !edit.isNone
    }

    /// Whether a GIF export is currently running, which closing cancels and waits to clean up.
    public var isMakingGIF: Bool {
        makingGIFTask != nil
    }

    /// Closes the window, keeping its edits; `done` runs once they are kept.
    public func close(then done: @escaping () -> Void) {
        closeIfSaved { if $0 { done() } }
    }

    public func closeIfSaved(then done: @escaping (Bool) -> Void) {
        guard !didClose else { return done(true) }
        closeCompletions.append(done)
        prepareToClose()
    }

    public override func close() { prepareToClose() }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard preparingToClose == nil, !didClose else { return false }
        if !hasUnkeptEdits, !isBusy, !model.isTrimming { return true }
        prepareToClose()
        return false
    }

    private func prepareToClose() {
        guard preparingToClose == nil, !didClose else { return }
        preparingToClose = Task {
            defer { preparingToClose = nil }
            guard let window, !(isBusy && keeping == nil && makingGIFTask == nil && exportingCopyTask == nil) else { return completeClose(false) }
            if model.isTrimming {
                // The trim bar holds the window open: it comes forward and says so, rather than Close and Quit doing nothing.
                window.makeKeyAndOrderFront(nil)
                closeNotice.show(String(localized: "Finish or cancel trimming first.", bundle: .module), near: NSEvent.mouseLocation)
                return completeClose(false)
            }
            let gif = makingGIFTask
            gif?.cancel()
            await gif?.value
            let exportCopy = exportingCopyTask
            exportCopy?.cancel()
            await exportCopy?.value
            if hasUnkeptEdits || keeping != nil, await keepEdits() == nil {
                guard let keepFailure else { return completeClose(false) }
                guard await confirmDiscard(window, keepFailure) else { return completeClose(false) }
            }
            window.close()
        }
    }

    private func completeClose(_ permitsClose: Bool) {
        let completions = closeCompletions
        closeCompletions.removeAll()
        completions.forEach { $0(permitsClose) }
    }

    public func windowWillClose(_ notification: Notification) {
        guard !didClose else { return }
        didClose = true
        model.showsGIFPopover = false
        stopPlaybackObservation()
        inspectorLoadTask?.cancel()
        inspectorLoadTask = nil
        filterThumbnailsTask?.cancel()
        filterThumbnailsTask = nil
        previewCompositionTask?.cancel()
        previewCompositionTask = nil
        playerView.player?.pause()
        playerView.player?.replaceCurrentItem(with: nil)
        playerView.player = nil
        gifView.image = nil
        windowLease?.end()
        windowLease = nil
        onClose?()
        completeClose(true)
    }

    // MARK: Movie Inspector

    public func toggleInspector() {
        toggleInspectorTab(.info)
    }

    public func toggleColorAdjustments() {
        guard !model.isGIF else { return }
        toggleInspectorTab(.adjust)
    }

    func toggleInspectorTab(_ tab: RecordingWindowModel.InspectorTab) {
        if model.showsInspector, model.inspectorTab == tab {
            setInspectorVisible(false)
            return
        }
        model.inspectorTab = tab
        if !model.showsInspector {
            setInspectorVisible(true)
        } else {
            activateCurrentInspectorTab()
        }
    }

    func selectInspectorTab(_ tab: RecordingWindowModel.InspectorTab) {
        guard model.inspectorTab != tab else { return }
        model.inspectorTab = tab
        if model.showsInspector {
            activateCurrentInspectorTab()
        }
    }

    public func setInspectorVisible(_ visible: Bool) {
        guard model.showsInspector != visible else { return }
        model.showsInspector = visible
        updateWindowWidthForInspector(visible: visible)
        if visible {
            activateCurrentInspectorTab()
            announce(String(localized: "Movie Inspector shown", bundle: .module))
        } else {
            stopPlaybackObservation()
            announce(String(localized: "Movie Inspector hidden", bundle: .module))
        }
    }

    private func activateCurrentInspectorTab() {
        if model.isGIF || model.inspectorTab == .info {
            if model.inspectorInfo == nil { loadInspectorInfo() }
            if !model.isGIF { startPlaybackObservation() }
        } else {
            stopPlaybackObservation()
            loadFilterThumbnailsIfNeeded()
        }
    }

    private func loadFilterThumbnailsIfNeeded() {
        guard !model.isGIF, model.filterThumbnails.isEmpty, filterThumbnailsTask == nil else { return }
        let url = fileURL
        filterThumbnailsTask = Task { [weak self] in
            let thumbnails = await Task.detached(priority: .userInitiated) { () -> [MediaImageFilter: CGImage] in
                let asset = AVURLAsset(url: url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 180, height: 180)
                guard let frame = try? await generator.image(at: .zero).image else { return [:] }
                return MediaColorAdjustments.filterThumbnails(from: frame, maxSide: 120)
            }.value
            guard let self, !Task.isCancelled, self.fileURL == url else { return }
            self.model.filterThumbnails = thumbnails
            self.filterThumbnailsTask = nil
        }
    }

    func setAdjustments(_ adjustments: MediaColorAdjustments) {
        guard !model.isGIF else { return }
        model.adjustments = adjustments
        liveAdjustments.current = adjustments
        applyLiveVideoAdjustments()
    }

    private func applyLiveVideoAdjustments() {
        guard !model.isGIF, let player = playerView.player, let item = player.currentItem else { return }
        if model.adjustments.isIdentity {
            previewCompositionTask?.cancel()
            previewCompositionTask = nil
            hasAttachedColorComposition = false
            item.videoComposition = nil
            return
        }
        if hasAttachedColorComposition {
            if abs(player.rate) < 0.001 {
                player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            return
        }
        guard previewCompositionTask == nil else { return }
        let asset = item.asset
        let adjustmentsBox = liveAdjustments
        previewCompositionTask = Task { [weak self, weak item] in
            let composition = try? await AVVideoComposition.videoComposition(with: asset) { request in
                let output = adjustmentsBox.current.apply(to: request.sourceImage)
                request.finish(with: output, context: MediaColorAdjustments.sharedContext)
            }
            guard let self, !Task.isCancelled, let item, self.playerView.player?.currentItem === item else { return }
            self.previewCompositionTask = nil
            guard !self.model.adjustments.isIdentity, let composition else { return }
            item.videoComposition = composition
            self.hasAttachedColorComposition = true
            if let player = self.playerView.player, abs(player.rate) < 0.001 {
                _ = await player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    private func updateWindowWidthForInspector(visible: Bool) {
        guard let window else { return }
        let baseMinWidth = Self.minimumWidth(isGIF: model.isGIF, mode: mode)
        let delta = Self.inspectorWidth
        let targetMinWidth = baseMinWidth + (visible ? delta : 0)
        window.minSize = CGSize(width: targetMinWidth, height: 360)

        var frame = window.frame
        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame
        if visible {
            let expanded = frame.width + delta
            if let screenFrame {
                frame.size.width = min(max(expanded, targetMinWidth), screenFrame.width)
                if frame.maxX > screenFrame.maxX {
                    frame.origin.x = max(screenFrame.minX, screenFrame.maxX - frame.size.width)
                }
            } else {
                frame.size.width = max(expanded, targetMinWidth)
            }
        } else {
            frame.size.width = max(frame.width - delta, baseMinWidth)
        }
        window.setFrame(frame, display: true, animate: false)
    }

    private func loadInspectorInfo() {
        inspectorLoadTask?.cancel()
        let url = fileURL
        let sourcePath = sourcePath
        let appName = appName
        model.isLoadingInspector = true
        inspectorLoadTask = Task { [weak self] in
            let info = await VideoInspectorInfo.load(from: url, sourcePath: sourcePath, appName: appName)
            guard let self, !Task.isCancelled, self.fileURL == url else { return }
            self.model.inspectorInfo = info
            self.model.isLoadingInspector = false
            if info.duration > 0 {
                self.model.playback.duration = info.duration
            }
        }
    }

    private func startPlaybackObservation() {
        stopPlaybackObservation()
        guard let player = playerView.player else { return }
        refreshPlaybackSnapshot()
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        playbackTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPlaybackSnapshot()
            }
        }
        playbackRateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshPlaybackSnapshot()
            }
        }
    }

    private func stopPlaybackObservation() {
        if let observer = playbackTimeObserver {
            playerView.player?.removeTimeObserver(observer)
            playbackTimeObserver = nil
        }
        playbackRateObservation?.invalidate()
        playbackRateObservation = nil
    }

    private func refreshPlaybackSnapshot() {
        guard let player = playerView.player else { return }
        let currentSeconds = player.currentTime().seconds
        let itemDuration = player.currentItem?.duration.seconds ?? 0
        model.playback.currentTime = currentSeconds.isFinite ? max(currentSeconds, 0) : 0
        if itemDuration.isFinite, itemDuration > 0 {
            model.playback.duration = itemDuration
        } else if let infoDuration = model.inspectorInfo?.duration, infoDuration > 0 {
            model.playback.duration = infoDuration
        }
        model.playback.rate = player.rate
        model.playback.displaySizeText = model.dimensions(model.scale)
    }

    // MARK: Edits

    /// The edits made so far: the part kept (QuickTime's trim sets the item's playback ends), the sound and its
    /// volume, the size, the quality.
    var edit: RecordingEdit {
        model.edit(timeRange: trimRange)
    }

    private var trimRange: CMTimeRange? {
        guard let item = playerView.player?.currentItem, item.duration.isNumeric else { return nil }
        let duration = item.duration
        let start = item.reversePlaybackEndTime.isNumeric ? max(item.reversePlaybackEndTime, .zero) : .zero
        let end = item.forwardPlaybackEndTime.isNumeric ? min(item.forwardPlaybackEndTime, duration) : duration
        // Within a hundredth of a second of both ends is no trim.
        let slack = CMTime(value: 1, timescale: 100)
        guard start > slack || end < duration - slack, end > start else { return nil }
        return CMTimeRange(start: start, end: end)
    }

    func beginTrimming() {
        guard playerView.canBeginTrimming else { return NSSound.beep() }
        model.isTrimming = true
        playerView.beginTrimming { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.model.isTrimming = false
                self.model.isTrimmed = self.trimRange != nil
            }
        }
    }

    func toggleAudio() {
        model.keepsAudio.toggle()
        playerView.player?.isMuted = !model.keepsAudio
        announce(model.keepsAudio ? String(localized: "Sound kept", bundle: .module) : String(localized: "Sound left out", bundle: .module))
    }

    func setScale(_ scale: Double) {
        model.scale = scale
        model.playback.displaySizeText = model.dimensions(scale)
    }

    func setQuality(_ quality: RecordingQuality) {
        model.quality = quality
    }

    /// Sets how loud the sound that stays is, in whole percents, and plays it that loud.
    func setVolume(_ volume: Double) {
        model.setVolume(volume)
        previewVolume()
    }

    /// Plays the movie at the volume chosen, through an audio mix that the export makes again, so the player's
    /// own volume stays the listener's.
    private func previewVolume() {
        guard let item = playerView.player?.currentItem else { return }
        guard !RecordingVolume.isFull(model.volume), !audioTracks.isEmpty else {
            item.audioMix = nil
            return
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(Float(model.volume), at: .zero)
            return parameters
        }
        item.audioMix = mix
    }

    /// Makes the edits and keeps them in the recording, once; returns the file that holds it, or nil when
    /// it was cancelled or failed (failure is said with a beep and an alert).
    private func keepEdits() async -> URL? {
        guard mode == .recordingEditor else { return fileURL }
        // Edits being kept already (Copy, then the window closed): wait for them rather than make them twice.
        if let keeping { return await keeping.value }
        let edit = edit
        guard !edit.isNone else { return fileURL }
        keepFailure = nil
        model.busy = String(localized: "Saving the recording…", bundle: .module)
        model.progress = nil
        model.canCancelBusy = true
        let task = Task { [weak self] () -> URL? in
            guard let self else { return nil }
            do {
                try Task.checkCancellation()
                let url = try await self.actions.keep(edit) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.keeping != nil else { return }
                        self.model.progress = fraction
                    }
                }
                try Task.checkCancellation()
                self.contentChanged(to: url)
                self.model.canRevert = true
                return url
            } catch {
                if !(error is CancellationError), !Task.isCancelled {
                    self.keepFailure = error
                    if self.preparingToClose == nil { self.fail(error) }
                }
                return nil
            }
        }
        keeping = task
        let url = await task.value
        keeping = nil
        model.busy = nil
        model.progress = nil
        model.canCancelBusy = false
        return url
    }

    /// Plays the recording now in `url`, with no edits made yet.
    private func reload(_ url: URL) {
        fileURL = url
        model.keepsAudio = true
        model.scale = 1
        model.volume = 1
        model.quality = .medium
        model.adjustments = .identity
        liveAdjustments.current = .identity
        hasAttachedColorComposition = false
        previewCompositionTask?.cancel()
        previewCompositionTask = nil
        filterThumbnailsTask?.cancel()
        filterThumbnailsTask = nil
        model.filterThumbnails = [:]
        model.isTrimmed = false
        playerView.player?.isMuted = false
        playerView.player?.replaceCurrentItem(with: AVPlayerItem(url: url))
        let asset = AVURLAsset(url: url)
        Task { [weak self] in
            // As it is shown: a movie from a phone held upright is encoded on its side.
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let loaded = try? await track.load(.naturalSize, .preferredTransform) {
                let shown = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
                self?.model.pixelWidth = Int(abs(shown.width).rounded())
                self?.model.pixelHeight = Int(abs(shown.height).rounded())
                if let self {
                    self.model.playback.displaySizeText = self.model.dimensions(self.model.scale)
                }
            }
        }
        loadAudio()
        inspectorLoadTask?.cancel()
        model.inspectorInfo = nil
        if model.showsInspector {
            activateCurrentInspectorTab()
            if model.inspectorTab == .info { refreshPlaybackSnapshot() }
        }
    }

    func contentChanged(to url: URL) {
        contentRevision += 1
        reload(url)
    }

    // MARK: Actions

    private var isBusy: Bool {
        makingGIFTask != nil || exportingCopyTask != nil || keeping != nil || model.busy != nil
    }

    func copyRecording() {
        guard !isBusy else { return NSSound.beep() }
        if mode == .player {
            actions.copy(fileURL)
            model.flashCopied()
            announce(String(localized: "Copied", bundle: .module))
            return
        }
        Task {
            guard let url = await keepEdits() else { return }
            actions.copy(url)
            model.flashCopied()
            announce(String(localized: "Copied", bundle: .module))
        }
    }

    func saveRecording() {
        guard mode == .recordingEditor else {
            saveAs()
            return
        }
        guard !isBusy else { return NSSound.beep() }
        Task {
            guard let url = await keepEdits() else { return }
            guard saveCopy(url) != nil else { return NSSound.beep() }
            model.flashSaved()
            announce(String(localized: "Saved", bundle: .module))
        }
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    @discardableResult
    func saveCopy(_ url: URL) -> URL? {
        guard let destination = actions.save(url) else { return nil }
        onSaved?(destination, true)
        return destination
    }

    func saveAs() {
        guard !isBusy, let window else {
            if isBusy { NSSound.beep() }
            return
        }
        Task {
            let sourceURL: URL
            if mode == .player {
                sourceURL = fileURL
            } else {
                guard let kept = await keepEdits() else { return }
                sourceURL = kept
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = sourceURL.lastPathComponent
            panel.allowedContentTypes = [UTType(filenameExtension: sourceURL.pathExtension) ?? .mpeg4Movie]
            let response = await panel.beginSheetModal(for: window)
            guard response == .OK, let destination = panel.url else { return }
            if mode == .player, !model.isGIF, !model.adjustments.isIdentity, let exportCopy = actions.exportCopy {
                let edit = RecordingEdit(adjustments: model.adjustments)
                exportPlayerCopy(edit: edit, to: destination, using: exportCopy)
                return
            }
            if let result = await saveCopyAs(from: sourceURL, to: destination) {
                switch result {
                case .saved(_):
                    model.flashSaved()
                case .failed(let failure):
                    fail(failure)
                case .cancelled:
                    break
                }
            }
        }
    }

    private func exportPlayerCopy(
        edit: RecordingEdit,
        to destination: URL,
        using exportCopy: @escaping (RecordingEdit, URL, @escaping @Sendable (Double) -> Void) async throws -> Void
    ) {
        guard exportingCopyTask == nil else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            self.model.busy = String(localized: "Exporting copy…", bundle: .module)
            self.model.progress = 0
            self.model.canCancelBusy = true
            defer {
                self.exportingCopyTask = nil
                self.model.busy = nil
                self.model.progress = nil
                self.model.canCancelBusy = false
            }
            do {
                try Task.checkCancellation()
                try await exportCopy(edit, destination) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.exportingCopyTask != nil else { return }
                        self.model.progress = fraction
                    }
                }
                try Task.checkCancellation()
                self.model.flashSaved()
                self.announce(String(localized: "Saved", bundle: .module))
            } catch {
                if !(error is CancellationError), !Task.isCancelled { self.fail(error) }
            }
        }
        exportingCopyTask = task
    }

    func saveCopyAs(from source: URL, to destination: URL?) async -> SaveOutcome? {
        await saveCopyAs(from: source, to: destination) { source, destination in
            await AtomicFileCopy.save(source, as: destination)
        }
    }

    func saveCopyAs(from source: URL, to destination: URL?, save: (URL, URL) async -> SaveOutcome) async -> SaveOutcome? {
        guard let destination else { return nil }
        let revision = contentRevision
        let edit = self.edit
        let outcome = await save(source, destination)
        if case .saved(let url) = outcome {
            onSaved?(url, revision == contentRevision && edit == self.edit)
        }
        return outcome
    }

    func makeGIF(options: GIFExportOptions? = nil) {
        model.showsGIFPopover = false
        guard makingGIFTask == nil, keeping == nil else { return }
        var edit = self.edit
        edit.gifOptions = options ?? model.currentGIFOptions()
        let task = Task { [weak self] in
            guard let self else { return }
            self.model.busy = String(localized: "Making the GIF…", bundle: .module)
            self.model.progress = 0
            self.model.canCancelBusy = true
            defer {
                self.makingGIFTask = nil
                self.model.busy = nil
                self.model.progress = nil
                self.model.canCancelBusy = false
            }
            do {
                try Task.checkCancellation()
                try await self.actions.makeGIF(edit) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.makingGIFTask != nil else { return }
                        self.model.progress = fraction
                    }
                }
                try Task.checkCancellation()
                self.announce(String(localized: "GIF made", bundle: .module))
            } catch {
                if !(error is CancellationError), !Task.isCancelled { self.fail(error) }
            }
        }
        makingGIFTask = task
    }

    func cancelBusy() {
        keeping?.cancel()
        makingGIFTask?.cancel()
        exportingCopyTask?.cancel()
    }

    /// Asks for confirmation before discarding edits or reverting to the original recording.
    func confirmRevert() {
        guard model.canRevert || model.isEdited else { return }
        guard let window else { return revert() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Revert to the original recording?", bundle: .module)
        alert.informativeText = String(localized: "Any trimming, sound, size, quality, or color edits will be lost.", bundle: .module)
        // Cancel first, so Return keeps the edits, as every other confirmation here puts the safe choice first.
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        let revertButton = alert.addButton(withTitle: String(localized: "Revert to Original", bundle: .module))
        revertButton.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.revert() }
        }
    }

    /// Forgets the edits not kept yet and puts the recording back as it was made.
    func revert() {
        guard !isBusy else { return NSSound.beep() }
        Task {
            guard model.canRevert else { return reload(fileURL) }
            model.busy = String(localized: "Reverting…", bundle: .module)
            model.progress = nil
            model.canCancelBusy = false
            defer {
                model.busy = nil
                model.progress = nil
            }
            do {
                let url = try await actions.revert()
                contentChanged(to: url)
                model.canRevert = false
            } catch {
                fail(error)
            }
        }
    }

    /// Opens the recording in the app the Save menu names, QuickTime Player, or Preview for a GIF: asked for by name, as
    /// OhMyShot may be the app that opens movies and pictures, and would only take it in again.
    func openInViewer() {
        guard !isBusy else { return NSSound.beep() }
        Task {
            let url: URL
            if mode == .player {
                url = fileURL
            } else {
                guard let kept = await keepEdits() else { return }
                url = kept
            }
            let identifier = model.isGIF ? "com.apple.Preview" : "com.apple.QuickTimePlayerX"
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return NSSound.beep() }
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                fail(error)
            }
        }
    }

    // MARK: Menu commands

    @objc func copy(_ sender: Any?) {
        copyRecording()
    }

    @objc func save(_ sender: Any?) {
        saveRecording()
    }

    @objc func saveScreenshotAs(_ sender: Any?) {
        saveAs()
    }

    @objc func toggleInspector(_ sender: Any?) {
        toggleInspector()
    }

    @objc func showColorAdjustments(_ sender: Any?) {
        toggleColorAdjustments()
    }

    @objc public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(save(_:)) {
            return mode == .recordingEditor && !isBusy
        }
        if menuItem.action == #selector(saveScreenshotAs(_:)) || menuItem.action == #selector(copy(_:)) {
            return !isBusy
        }
        if menuItem.action == #selector(toggleInspector(_:)) {
            menuItem.title = model.showsInspector && (model.isGIF || model.inspectorTab == .info)
                ? String(localized: "Hide Movie Inspector", bundle: .module)
                : String(localized: "Show Movie Inspector", bundle: .module)
            return true
        }
        if menuItem.action == #selector(showColorAdjustments(_:)) {
            return !model.isGIF
        }
        return true
    }

    // MARK: Private

    private func fail(_ error: any Error) {
        NSSound.beep()
        let alert = NSAlert(error: error)
        let exportFailure = error as? ExportFailure
        if let exportFailure {
            alert.messageText = exportFailure.summary
            alert.informativeText = exportFailure.detail
        }
        guard let window, window.isVisible else {
            // Edits kept as the window closed: said in an alert of its own, so they are not lost without a word.
            if exportFailure == nil {
                alert.messageText = String(localized: "The edited recording couldn’t be kept", bundle: .module)
            }
            NSApp.activate()
            alert.runModal()
            return
        }
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    private func announce(_ message: String) {
        VoiceOver.announce(message, from: window)
    }

    #if DEBUG
    /// For scripted screenshots that show nothing: the window behind the wallpaper in the middle of the
    /// main display, ordered in without making the app active.
    public func showBehindWallpaper() {
        guard let window else { return }
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        if let screen = NSScreen.screens.first {
            window.setFrameOrigin(CGPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.midY - window.frame.height / 2))
        }
        window.orderFront(nil)
    }

    /// Edits as the toolbar would make them, for scripted checks: a trim to `range`, the sound, the size, and
    /// the volume and quality.
    public func debugEdit(
        trim range: CMTimeRange?, keepsAudio: Bool, scale: Double, volume: Double = 1, quality: RecordingQuality = .medium
    ) {
        if let range, let item = playerView.player?.currentItem {
            item.reversePlaybackEndTime = range.start
            item.forwardPlaybackEndTime = range.end
            model.isTrimmed = true
        }
        if keepsAudio != model.keepsAudio { toggleAudio() }
        setScale(scale)
        setVolume(volume)
        setQuality(quality)
    }

    /// Forgets the edits and closes, for cleaning up after scripted checks.
    public func debugDiscardAndClose() {
        model.keepsAudio = true
        model.scale = 1
        model.volume = 1
        model.quality = .medium
        model.adjustments = .identity
        liveAdjustments.current = .identity
        hasAttachedColorComposition = false
        if let item = playerView.player?.currentItem {
            item.reversePlaybackEndTime = .invalid
            item.forwardPlaybackEndTime = .invalid
        }
        window?.close()
    }

    /// Copies, saves, or makes a GIF as the toolbar would, for scripted checks.
    public func debugPerform(_ action: String) {
        switch action {
        case "copy": copyRecording()
        case "save": saveRecording()
        case "gif": makeGIF()
        case "revert": revert()
        case "close": window?.performClose(nil)
        default: break
        }
    }
    #endif
}

@MainActor
@Observable
final class RecordingWindowModel {
    enum InspectorTab: Hashable {
        case info
        case adjust
    }

    weak var controller: RecordingWindowController?
    var mode: RecordingWindowController.Mode = .recordingEditor
    var isGIF = false
    var hasAudio = false
    var keepsAudio = true
    var scale = 1.0
    /// How loud the sound that stays is, from 0 to 1.
    var volume = 1.0
    var quality = RecordingQuality.medium
    var adjustments = MediaColorAdjustments.identity
    var filterThumbnails: [MediaImageFilter: CGImage] = [:]
    var inspectorTab: InspectorTab = .info
    var pixelWidth = 0
    var pixelHeight = 0
    var pixelsPerPoint = 2.0
    var showsGIFPopover = false
    var defaultGIFFrameRate = 15
    var gifFrameRate = 15
    var gifScale = 1.0
    var isTrimmed = false
    var isTrimming = false
    /// What the window is doing that takes a moment, shown over the recording; nil when nothing is.
    var busy: String?
    /// Determinate progress (0…1) while saving or making a GIF; nil shows an indeterminate indicator.
    var progress: Double?
    /// Whether the active busy task supports cancellation.
    var canCancelBusy = false
    var canRevert = false
    var showsInspector = false
    var inspectorInfo: VideoInspectorInfo?
    var isLoadingInspector = false
    var playback = RecordingPlaybackSnapshot()
    var copied = false
    var saved = false
    @ObservationIgnored private var copiedReset: Task<Void, Never>?
    @ObservationIgnored private var savedReset: Task<Void, Never>?

    /// The sizes Size offers: the recording's own, then smaller.
    static let scales = [1.0, 0.75, 0.5, 0.25]
    /// Frame-rate presets offered in the Make GIF popover.
    static let gifFrameRates = [10, 15, 20, 30]
    /// Relative scale presets offered in the Make GIF popover (against on-screen 1× size).
    static let gifScales = [1.0, 0.75, 0.5]

    /// Sorted unique frame rates for the Make GIF popover, retaining a custom default if configured.
    var gifFrameRateOptions: [Int] {
        var rates = Self.gifFrameRates
        for candidate in [defaultGIFFrameRate, gifFrameRate] where !rates.contains(candidate) {
            rates.append(candidate)
        }
        return rates.sorted()
    }

    /// The recording's size at `scale`, in pixels, both sides even: "1000 × 640".
    func dimensions(_ scale: Double) -> String {
        let width = Int((Double(pixelWidth) * scale).rounded()), height = Int((Double(pixelHeight) * scale).rounded())
        return "\(width - width % 2) × \(height - height % 2)"
    }

    /// Resulting even pixel dimensions for a GIF exported at `gifScale` relative to the recording's on-screen 1× size,
    /// honoring `GIFMaker.Options.maxPixelSide` (1920 px) as well as the chosen Size.
    func gifDimensions(scale gifScale: Double) -> String {
        let clampedGIFScale = min(max(gifScale, 0.25), 1.0)
        let effectiveScale = min(scale, 1.0 / max(pixelsPerPoint, 1.0)) * clampedGIFScale
        let maxSide = 1920.0
        let rawWidth = Double(pixelWidth) * effectiveScale
        let rawHeight = Double(pixelHeight) * effectiveScale
        let longest = max(rawWidth, rawHeight, 1)
        let fit = longest > maxSide ? maxSide / longest : 1.0
        let width = max(2, Int((rawWidth * fit).rounded()) & ~1)
        let height = max(2, Int((rawHeight * fit).rounded()) & ~1)
        return "\(width) × \(height)"
    }

    /// Current one-off GIF export overrides selected in the Make GIF popover.
    func currentGIFOptions() -> GIFExportOptions {
        GIFExportOptions(framesPerSecond: gifFrameRate, scale: gifScale)
    }

    /// A size's name with what it makes: "Half Size (1000 × 640)".
    func sizeTitle(_ scale: Double) -> String {
        let dimensions = dimensions(scale)
        return switch scale {
        case 1: String(localized: "Full Size (\(dimensions))", bundle: .module)
        case 0.75: String(localized: "Three Quarters (\(dimensions))", bundle: .module)
        case 0.5: String(localized: "Half Size (\(dimensions))", bundle: .module)
        default: String(localized: "Quarter Size (\(dimensions))", bundle: .module)
        }
    }

    var isEdited: Bool {
        isTrimmed || !keepsAudio || scale < 1 || !RecordingVolume.isFull(volume) || quality != .medium || !adjustments.isIdentity
    }

    /// Sets the volume in whole percents between 0 and 100, so the slider's far end is exactly full.
    func setVolume(_ volume: Double) {
        self.volume = (min(max(volume, 0), 1) * 100).rounded() / 100
    }

    /// The edits made so far, keeping the part `timeRange` says. A recording without sound has no sound to
    /// keep or quiet.
    func edit(timeRange: CMTimeRange?) -> RecordingEdit {
        RecordingEdit(
            timeRange: timeRange, keepsAudio: !hasAudio || keepsAudio, scale: scale, volume: hasAudio ? volume : 1,
            quality: quality, adjustments: adjustments
        )
    }

    func flashCopied() {
        copied = true
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }

    func flashSaved() {
        saved = true
        savedReset?.cancel()
        savedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.saved = false
        }
    }
}

struct RecordingWindowView: View {
    @Bindable var model: RecordingWindowModel
    let content: NSView

    var body: some View {
        HStack(spacing: 0) {
            PlayerArea(view: content)
                .disabled(model.busy != nil)
                .overlay {
                    if let busy = model.busy {
                        VStack(spacing: 10) {
                            if let progress = model.progress {
                                let percent = Int((min(max(progress, 0), 1) * 100).rounded())
                                ProgressView(value: progress)
                                    .frame(width: 180)
                                HStack(spacing: 6) {
                                    Text(busy)
                                    Text(verbatim: "\(percent)%")
                                        .monospacedDigit()
                                }
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            } else {
                                ProgressView()
                                    .controlSize(.regular)
                                Text(busy)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if model.canCancelBusy {
                                Button(role: .cancel) {
                                    model.controller?.cancelBusy()
                                } label: {
                                    Text("Cancel", bundle: .module)
                                }
                                .keyboardShortcut(.cancelAction)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 16)
                        // Opaque behind its text, over whatever frame the movie shows.
                        .windowNoticeCard()
                        .accessibilityElement(children: .contain)
                    }
                }
                .background(.black)

            if model.showsInspector {
                Divider()
                RecordingInspectorPanel(model: model)
                    .frame(width: RecordingWindowController.inspectorWidth)
            }
        }
        .toolbar { toolbar }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.mode == .player {
            if !model.isGIF {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.controller?.toggleColorAdjustments()
                    } label: {
                        Label {
                            Text("Adjust", bundle: .module)
                        } icon: {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(!model.adjustments.isIdentity || (model.showsInspector && model.inspectorTab == .adjust) ? Color.accentColor : Color.primary)
                        }
                    }
                    .disabled(model.busy != nil)
                    .help(Text("Color adjustments and image filters", bundle: .module))
                    .accessibilityValue(!model.adjustments.isIdentity ? Text("Adjusted", bundle: .module) : Text("Default", bundle: .module))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.controller?.toggleInspector()
                } label: {
                    Label {
                        Text("Inspector", bundle: .module)
                    } icon: {
                        Image(systemName: model.showsInspector && (model.isGIF || model.inspectorTab == .info) ? "info.circle.fill" : "info.circle")
                    }
                }
                .help(Text("Show Movie Inspector (⌘I)", bundle: .module))
                .accessibilityValue(model.showsInspector ? Text("On", bundle: .module) : Text("Off", bundle: .module))
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { model.controller?.revealInFinder() } label: {
                        Text("Reveal in Finder", bundle: .module)
                    }
                    Button { model.controller?.openInViewer() } label: {
                        model.isGIF ? Text("Open in Preview", bundle: .module) : Text("Open in QuickTime Player", bundle: .module)
                    }
                    Divider()
                    Button { model.controller?.saveAs() } label: {
                        Text("Export Copy…", bundle: .module)
                    }
                } label: {
                    Label {
                        Text("More", bundle: .module)
                    } icon: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                .menuIndicator(.hidden)
                .disabled(model.busy != nil)
                .help(Text("More actions", bundle: .module))
            }
        } else {
            if !model.isGIF {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        model.controller?.beginTrimming()
                    } label: {
                        Label { Text("Trim", bundle: .module) } icon: { Image(systemName: "timeline.selection") }
                    }
                    .disabled(model.isTrimming || model.busy != nil)
                    .help(Text("Trim the start and end", bundle: .module))
                    if model.hasAudio {
                        Button {
                            model.controller?.toggleAudio()
                        } label: {
                            Label {
                                model.keepsAudio ? Text("Sound", bundle: .module) : Text("No Sound", bundle: .module)
                            } icon: {
                                Image(systemName: model.keepsAudio ? "speaker.wave.2" : "speaker.slash")
                            }
                        }
                        .disabled(model.busy != nil)
                        .help(model.keepsAudio ? Text("Leave the sound out", bundle: .module) : Text("Keep the sound", bundle: .module))
                        .accessibilityValue(model.keepsAudio ? Text("On", bundle: .module) : Text("Off", bundle: .module))
                        // How loud the sound is in the recording kept; dimmed while it is left out. Without a step, so it
                        // draws no tick marks (setVolume rounds to whole percents).
                        Slider(value: Binding(get: { model.volume }, set: { model.controller?.setVolume($0) }), in: 0...1)
                            .frame(width: 80)
                            .disabled(!model.keepsAudio || model.busy != nil)
                            .help(Text("Make the sound quieter", bundle: .module))
                            .accessibilityLabel(Text("Volume", bundle: .module))
                            .accessibilityValue(Text("\(Int((model.volume * 100).rounded())) percent", bundle: .module))
                    }
                    // The size the recording will have, as the editor's zoom shows its scale.
                    Menu {
                        ForEach(RecordingWindowModel.scales, id: \.self) { scale in
                            Toggle(isOn: Binding(get: { model.scale == scale }, set: { if $0 { model.controller?.setScale(scale) } })) {
                                Text(verbatim: model.sizeTitle(scale))
                            }
                        }
                    } label: {
                        Text(verbatim: model.dimensions(model.scale)).monospacedDigit()
                    }
                    .fixedSize()
                    .disabled(model.busy != nil)
                    .help(Text("Make the recording smaller", bundle: .module))
                    .accessibilityLabel(Text("Size", bundle: .module))
                    .accessibilityValue(Text(verbatim: model.sizeTitle(model.scale)))
                    // How closely the picture is encoded when it has to be encoded again.
                    Menu {
                        ForEach(RecordingQuality.allCases, id: \.self) { quality in
                            Toggle(isOn: Binding(get: { model.quality == quality }, set: { if $0 { model.controller?.setQuality(quality) } })) {
                                Text(verbatim: quality.menuTitle)
                            }
                        }
                    } label: {
                        Text(verbatim: model.quality.title)
                    }
                    .fixedSize()
                    .disabled(model.busy != nil)
                    .help(Text("How closely the picture is encoded when the recording is kept: High makes a larger file, Low a smaller one", bundle: .module))
                    .accessibilityLabel(Text("Quality", bundle: .module))
                    .accessibilityValue(Text(verbatim: model.quality.menuTitle))
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        guard model.busy == nil else { return }
                        model.showsGIFPopover.toggle()
                    } label: {
                        Label { Text("Make GIF", bundle: .module) } icon: { Image(systemName: "photo.stack") }
                    }
                    .disabled(model.busy != nil)
                    .help(Text("Make a GIF of the recording, without sound, as large as it was on screen or smaller as Size says", bundle: .module))
                    .popover(isPresented: $model.showsGIFPopover, arrowEdge: .bottom) {
                        MakeGIFPopoverView(model: model)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.controller?.toggleColorAdjustments()
                    } label: {
                        Label {
                            Text("Adjust", bundle: .module)
                        } icon: {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(!model.adjustments.isIdentity || (model.showsInspector && model.inspectorTab == .adjust) ? Color.accentColor : Color.primary)
                        }
                    }
                    .disabled(model.busy != nil)
                    .help(Text("Color adjustments and image filters", bundle: .module))
                    .accessibilityValue(!model.adjustments.isIdentity ? Text("Adjusted", bundle: .module) : Text("Default", bundle: .module))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.controller?.toggleInspector()
                } label: {
                    Label {
                        Text("Inspector", bundle: .module)
                    } icon: {
                        Image(systemName: model.showsInspector && (model.isGIF || model.inspectorTab == .info) ? "info.circle.fill" : "info.circle")
                    }
                }
                .help(Text("Show Movie Inspector (⌘I)", bundle: .module))
                .accessibilityValue(model.showsInspector ? Text("On", bundle: .module) : Text("Off", bundle: .module))
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { model.controller?.saveAs() } label: { Text("Save As…", bundle: .module) }
                    Button { model.controller?.openInViewer() } label: {
                        model.isGIF ? Text("Open in Preview", bundle: .module) : Text("Open in QuickTime Player", bundle: .module)
                    }
                    if !model.isGIF {
                        Divider()
                        Button { model.controller?.confirmRevert() } label: { Text("Revert to Original", bundle: .module) }
                            .disabled(!model.canRevert && !model.isEdited)
                    }
                } label: {
                    Label {
                        model.saved ? Text("Saved", bundle: .module) : Text("Save", bundle: .module)
                    } icon: {
                        Image(nsImage: Theme.symbol(
                            model.saved ? "checkmark" : "square.and.arrow.down",
                            described: model.saved ? String(localized: "Saved", bundle: .module) : String(localized: "Save", bundle: .module)
                        ))
                    }
                } primaryAction: {
                    model.controller?.saveRecording()
                }
                .disabled(model.busy != nil)
                .help(Text("Save a Copy (⌘S)", bundle: .module))
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.controller?.copyRecording()
                } label: {
                    Label {
                        model.copied ? Text("Copied", bundle: .module) : Text("Copy", bundle: .module)
                    } icon: {
                        Image(systemName: model.copied ? "checkmark" : "doc.on.doc")
                    }
                    .labelStyle(.titleAndIcon)
                }
                .prominentGlassButtonStyle()
                .disabled(model.busy != nil)
                .help(Text("Copy the recording (⌘C)", bundle: .module))
            }
        }
    }
}

extension RecordingQuality {
    /// The name the toolbar shows: "High Quality".
    var title: String {
        switch self {
        case .high: String(localized: "High Quality", bundle: .module)
        case .medium: String(localized: "Medium Quality", bundle: .module)
        case .low: String(localized: "Low Quality", bundle: .module)
        }
    }

    /// The name in the menu, with what it makes: "Medium (as recorded)".
    var menuTitle: String {
        switch self {
        case .high: String(localized: "High (larger file)", bundle: .module)
        case .medium: String(localized: "Medium (as recorded)", bundle: .module)
        case .low: String(localized: "Low (smaller file)", bundle: .module)
        }
    }
}

/// One-off GIF frame-rate and scale options popover anchored to the recording window's Make GIF toolbar button.
struct MakeGIFPopoverView: View {
    @Bindable var model: RecordingWindowModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    private static let width: CGFloat = 320

    var body: some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let dimensions = model.gifDimensions(scale: model.gifScale)
        let scalePercent = Int((model.gifScale * 100).rounded())

        VStack(alignment: .leading, spacing: 12) {
            Text("Make GIF", bundle: .module)
                .font(.headline)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Frame Rate", bundle: .module)
                        .font(.callout)
                    GIFSegmentedControl(
                        selection: $model.gifFrameRate,
                        options: model.gifFrameRateOptions.map { fps in
                            (fps, localized("\(fps) fps"))
                        },
                        accessibilityLabel: localized("Frame Rate")
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(increased ? 0.9 : 0.55))
                    .frame(height: increased ? 1 : 0.5)
                    .padding(.leading, 12)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text("Scale", bundle: .module)
                            .font(.callout)
                        Spacer(minLength: 8)
                        Text(verbatim: dimensions)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Output size \(dimensions)", bundle: .module))
                    }
                    GIFSegmentedControl(
                        selection: $model.gifScale,
                        options: RecordingWindowModel.gifScales.map { scale in
                            (scale, "\(Int((scale * 100).rounded()))%")
                        },
                        accessibilityLabel: localized("Scale"),
                        accessibilityValue: localized("\(scalePercent) percent, \(dimensions)")
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .background(Color.primary.opacity(dark ? 0.055 : 0.035), in: cardShape)
            .overlay(
                cardShape.strokeBorder(
                    Color.primary.opacity(increased ? (dark ? 0.45 : 0.35) : (dark ? 0.11 : 0.08)),
                    lineWidth: increased ? 1 : 0.5
                )
            )

            Text("Applies to this GIF only.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button(role: .cancel) {
                    model.showsGIFPopover = false
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    model.controller?.makeGIF()
                } label: {
                    Text("Make GIF", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy != nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(width: Self.width)
        // Opaque under the text: the popover's glass is its rim, never what the recording shows through.
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }
}

/// Full-width native `NSSegmentedControl` with `.fillEqually` distribution so Frame Rate and Scale bars align
/// edge-to-edge regardless of segment count or locale.
private struct GIFSegmentedControl<Value: Equatable>: NSViewRepresentable {
    @Binding var selection: Value
    let options: [(Value, String)]
    let accessibilityLabel: String
    var accessibilityValue: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, values: options.map(\.0))
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(\.1),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
        control.segmentDistribution = .fillEqually
        control.controlSize = .regular
        control.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sync(control)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.values = options.map(\.0)
        if control.segmentCount != options.count {
            control.segmentCount = options.count
        }
        for (index, (_, title)) in options.enumerated() where control.label(forSegment: index) != title {
            control.setLabel(title, forSegment: index)
        }
        sync(control)
    }

    private func sync(_ control: NSSegmentedControl) {
        if let index = options.firstIndex(where: { $0.0 == selection }), control.selectedSegment != index {
            control.selectedSegment = index
        }
        control.setAccessibilityLabel(accessibilityLabel)
        if let accessibilityValue {
            control.setAccessibilityValue(accessibilityValue)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<Value>
        var values: [Value]

        init(selection: Binding<Value>, values: [Value]) {
            self.selection = selection
            self.values = values
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard values.indices.contains(index) else { return }
            selection.wrappedValue = values[index]
        }
    }
}

/// Hosts the player (or the GIF) in the SwiftUI window.
struct PlayerArea: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
