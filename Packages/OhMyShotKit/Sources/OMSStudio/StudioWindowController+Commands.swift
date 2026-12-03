import AppKit
import AVFoundation

extension StudioWindowController {
    /// Window-level timeline shortcuts active whenever focus is not in a text field, so clicking transport
    /// or inspector controls never breaks arrow seeking, Option-arrow edit navigation, J/K/L shuttle,
    /// comma/period frame stepping, Command zoom, or I/O marking. Delete is the focused editing surface's; only with
    /// nothing holding the keys does it remove what is chosen on the timeline, so an inspector control keeps its own.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let window, window.attachedSheet == nil else { return false }
        if model.progress != nil { return handleProgressKey(event) }
        guard !(window.firstResponder is NSText) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.contains(.command) {
            return nudgeRedactionStart(event, modifiers: modifiers) || handleZoomKey(event, modifiers: modifiers)
        }
        guard !modifiers.contains(.control) else { return false }

        switch event.keyCode {
        case 123, 124:
            return handleArrow(event, modifiers: modifiers, window: window)
        case 53:
            guard modifiers.isEmpty, studio.selection != .none else { return false }
            if !event.isARepeat { studio.selection = .none }
            return true
        case 51, 117:
            guard modifiers.isEmpty, window.firstResponder === window, studio.selection != .none else { return false }
            if !event.isARepeat { studio.deleteSelection() }
            return true
        default:
            return handleTransportKey(event, modifiers: modifiers)
        }
    }

    /// ⌘← and ⌘→ move the start of the redaction whose segment has the keys by a frame. Control, which the segment
    /// takes too, is the system's for changing Spaces unless that is turned off, so it seldom arrives.
    private func nudgeRedactionStart(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers == .command, event.keyCode == 123 || event.keyCode == 124, model.redactionSegmentFocused,
              let mask = studio.project.redactions.first(where: { $0.id == studio.selectedRedaction }) else { return false }
        let frame = 1 / Double(studio.project.resolvedFramesPerSecond)
        studio.updateRedaction(StudioRedactionLane.edited(
            mask, edge: .start, shift: event.keyCode == 123 ? -frame : frame, duration: studio.duration
        ))
        return true
    }

    private func handleProgressKey(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53 else { return false }
        if isMakingGIF { cancelGIF() } else { cancelExport() }
        return true
    }

    private func handleZoomKey(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers == .command || modifiers == [.command, .shift] else { return false }
        switch (event.charactersIgnoringModifiers, event.keyCode) {
        case ("=", _), ("+", _), (_, 24), (_, 69):
            model.requestTimelineZoom(.zoomIn)
        default:
            guard modifiers == .command else { return false }
            switch (event.charactersIgnoringModifiers, event.keyCode) {
            case ("-", _), (_, 27), (_, 78): model.requestTimelineZoom(.zoomOut)
            case ("0", _), (_, 29), (_, 82): model.requestTimelineZoom(.reset)
            default: return false
            }
        }
        return true
    }

    private func handleArrow(_ event: NSEvent, modifiers: NSEvent.ModifierFlags, window: NSWindow) -> Bool {
        let forward = event.keyCode == 124
        if modifiers == .option {
            chooseAdjacent(forward: forward)
            return true
        }
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        // Yield plain/Shift arrow keys to the zoom target overlay or active inspector controls (sliders, segmented controls, steppers).
        guard !model.isAimingFocused, !model.redactionCanvasFocused, !model.redactionSegmentFocused,
              !(window.firstResponder is NSSlider),
              !(window.firstResponder is NSSegmentedControl),
              !(window.firstResponder is NSStepper) else { return false }
        let step = modifiers.contains(.shift) ? 1.0 : 0.1
        let maxMovie = studio.composition?.duration ?? studio.movieTime(studio.duration)
        let targetMovie = min(max(loadedMovieTime(studio.time) + (forward ? step : -step), 0), max(0, maxMovie))
        seek(toRecordingTime: loadedRecordingTime(targetMovie))
        model.reveal(studio.time)
        return true
    }

    private func handleTransportKey(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.isEmpty || modifiers == .shift, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if key == "i" || key == "o" {
            if !event.isARepeat { mark(start: key == "i") }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch key {
        case ",", ".":
            stepFrame(forward: key == ".")
        case "j", "k", "l":
            handleShuttleKey(key, event: event)
        default:
            return false
        }
        return true
    }

    private func handleShuttleKey(_ key: String, event: NSEvent) {
        if event.isARepeat, key != "j" || player.currentItem?.canPlayReverse == true { return }
        switch key {
        case "j": shuttleReverse()
        case "k": pausePlayback()
        default: shuttleForward()
        }
    }

    /// Option-arrows reach every edit, including edits outside the current viewport, without using a mouse.
    func chooseAdjacent(forward: Bool) {
        let items = StudioTimelineNavigation.items(
            zooms: studio.project.zooms, cuts: studio.project.cuts,
            layouts: studio.canChangeLayoutAlongTheTimeline ? studio.project.cameraSegments : [],
            speeds: studio.project.speeds, redactions: studio.project.redactions
        )
        guard let chosen = StudioTimelineNavigation.adjacent(
            in: items, selection: studio.selection, time: studio.time, forward: forward
        ) else { return }
        studio.selection = chosen.selection
        seek(toRecordingTime: chosen.start)
        model.reveal(chosen.start)
    }

    /// I chooses a stretch from the playhead (to the end of the one chosen, or of the recording); O to it.
    func mark(start: Bool) {
        let now = studio.time
        let range = studio.selectedRange
        let lower = start ? now : (range?.lowerBound ?? 0)
        let upper = start ? (range?.upperBound ?? studio.duration) : now
        studio.selection = upper - lower > StudioDocument.shortestCut ? .range(lower...upper) : .none
    }

    /// `L` shuttle: plays forward at 1×, then steps 2× and 4× on repeated presses.
    func shuttleForward() {
        guard !studio.compositionFailed, let composition = studio.composition else { return }
        let next = StudioShuttle.nextForwardRate(from: player.rate)
        if player.rate <= 0, loadedMovieTime(studio.time) >= composition.duration - 0.05 {
            seek(toRecordingTime: 0)
        }
        player.rate = next
        studio.isPlaying = true
        model.shuttleRate = next
    }

    /// `J` shuttle: plays backward at −1× / −2× when supported, otherwise steps cleanly backward.
    func shuttleReverse() {
        guard !studio.compositionFailed, studio.composition != nil else { return }
        let item = player.currentItem
        if let next = StudioShuttle.nextReverseRate(
            from: player.rate,
            canPlayReverse: item?.canPlayReverse ?? false,
            canPlayFastReverse: item?.canPlayFastReverse ?? false
        ) {
            if loadedMovieTime(studio.time) <= 0.02 {
                pausePlayback()
                return
            }
            player.rate = next
            studio.isPlaying = true
            model.shuttleRate = next
        } else {
            pausePlayback()
            let step = max(0.25, 1.0 / Double(studio.project.resolvedFramesPerSecond))
            seek(toRecordingTime: studio.time - step)
            model.reveal(studio.time)
        }
    }

    /// `,` / `.` single-frame step, pausing playback first. Steps in output movie time so cuts are jumped cleanly
    /// and speed stretches step by actual output frames.
    func stepFrame(forward: Bool) {
        guard !studio.compositionFailed, let composition = studio.composition else { return }
        pausePlayback()
        let delta = 1.0 / Double(studio.project.resolvedFramesPerSecond)
        let targetMovie = min(max(loadedMovieTime(studio.time) + (forward ? delta : -delta), 0), max(0, composition.duration))
        seek(toRecordingTime: loadedRecordingTime(targetMovie))
        model.reveal(studio.time)
    }
}

/// Pure `J`/`K`/`L` shuttle playback rate transitions, testable without an active `AVPlayer`.
nonisolated enum StudioShuttle {
    /// Steps forward shuttle speed: paused or reverse -> `1×`, `1×` -> `2×`, `2×` -> `4×`, clamped at `4×`.
    static func nextForwardRate(from current: Float) -> Float {
        if current < 0.5 { return 1 }
        if current < 1.5 { return 2 }
        return 4
    }

    /// Steps reverse shuttle speed when supported: paused or forward -> `−1×`, `−1×` -> `−2×` (when fast reverse is supported).
    /// Returns `nil` when reverse playback isn't supported so callers fall back to stepping backward.
    static func nextReverseRate(from current: Float, canPlayReverse: Bool, canPlayFastReverse: Bool) -> Float? {
        guard canPlayReverse else { return nil }
        if current > -0.5 { return -1 }
        return canPlayFastReverse ? -2 : -1
    }
}
