import AppKit
import CoreGraphics
import Foundation
import OMSCapture
import OMSCore
import OMSDesign
import OMSRecording
import OMSStudio
import OMSUI
import OSLog
import ScreenCaptureKit

private struct StoppedTelemetry {
    let raw: StudioTelemetry?
    let movieStart: Double?
    let cameraStart: Double?
    let pauses: [StudioDraftTelemetry.Pause]
    let fills: [StudioDraftTelemetry.CameraFillChange]
    let bubble: StudioProject.Camera
}

private struct RecoveryCounts {
    var studio = 0
    var withoutTelemetry = 0
    var plain = 0
}

extension RecordingCoordinator {
    /// Confirms before discarding the active recording from the status bar menu (prevents accidental single-click loss).
    func confirmAndDelete() {
        guard session != nil else { return }
        // The alert takes the keys from the app being recorded; a cancel hands them back.
        let recorded = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Delete Recording?")
        alert.informativeText = String(localized: "The current recording will be permanently discarded.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.buttons.last?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            delete()
        } else if let recorded, !recorded.isActive {
            NSApp.yieldActivation(to: recorded)
            recorded.activate(from: .current, options: [])
        }
    }

    /// Stops and throws the recording away.
    func delete() {
        guard let session else { return }
        phase = .idle
        detachCameraNow(session.camera)
        endChrome(for: session.recorder)
        discard(session)
        VoiceOver.announce(String(localized: "Recording deleted."))
    }

    func discard(_ session: Session) {
        session.telemetry?.stop()
        Task {
            await session.checkpointer?.cancel()
            await session.camera?.cancel()
            await session.recorder.cancel()
            drafts.remove(session.draft)
        }
    }

    /// The stream ended on its own: a display went away, Screen Recording was turned off, or the system's
    /// own control stopped sharing. What was recorded is kept.
    func streamStopped(_ error: any Error) {
        guard let session else { return }
        let reason = error as NSError
        if reason.domain == SCStreamError.errorDomain, reason.code == SCStreamError.Code.userStopped.rawValue {
            return stop()
        }
        Log.recording.error("Recording stream interrupted: \(Log.kind(of: error), privacy: .public), \(reason.localizedDescription, privacy: .private)")
        stop(interruption: .streamStopped(stoppedAt: session.recorder.elapsed, reason: reason.localizedDescription))
    }

    /// The movie writer failed while recording (e.g. disk full or encoder error): stop at once and salvage
    /// everything committed so far, then tell the user visibly when it stopped and up to where was kept.
    func writerFailed(_ failure: RecordingWriter.Failure) {
        guard let session else { return }
        let stoppedAt = session.recorder.elapsed
        let written = Duration.seconds(max(0, failure.writtenDuration.seconds))
        Log.recording.error("Recording writer failed at \(RecordingControlBar.format(stoppedAt), privacy: .public) (written \(RecordingControlBar.format(written), privacy: .public)): \(failure.message, privacy: .public)")
        stop(interruption: .writerFailed(stoppedAt: stoppedAt, writtenDuration: written))
    }

    /// Stops, then finishes and keeps the recording; one still starting, as soon as it has started.
    func stop() {
        stop(interruption: nil)
    }

    func stop(interruption: Interruption?) {
        if case .starting(let plan, _) = phase { phase = .starting(plan, stops: true) }
        guard let session else { return }
        let makesGIF = session.plan.choices.output == .gif
        if makesGIF { makingGIFs += 1 }
        // Capture the bubble's latest dragged corner before `endChrome()` hides the bubble panel.
        if session.camera != nil {
            syncCameraBubbleCorner(for: session.plan, recorded: session.source.frame)
            checkpointTelemetry()
        }
        let telemetryAtStop = session.telemetry?.stop()
        let snapshot = StoppedTelemetry(
            raw: telemetryAtStop, movieStart: movieStartHostTime, cameraStart: cameraStartHostTime, pauses: recordingPauses,
            fills: cameraFills.map { StudioDraftTelemetry.CameraFillChange(time: $0.time, fills: $0.fills) }, bubble: cameraBubble
        )
        detachCameraNow(session.camera)
        phase = .idle
        finishing += 1
        endChrome(for: session.recorder)
        Task {
            defer {
                if makesGIF { madeGIF() }
                finished()
            }
            await finishStoppedRecording(session, snapshot: snapshot, interruption: interruption)
        }
    }

    private func finishStoppedRecording(_ session: Session, snapshot: StoppedTelemetry, interruption: Interruption?) async {
        do {
            let statistics = try await session.recorder.stop()
            let telemetry = await finalizeTelemetry(session, snapshot: snapshot, statistics: statistics)
            await keep(
                session.draft, plan: session.plan, displayID: session.plan.display.id, writer: statistics,
                telemetry: telemetry, interruption: interruption
            )
        } catch RecordingWriter.WriterError.noFrames {
            await discardEmptyRecording(session, interruption: interruption)
        } catch {
            // The movie may still be readable up to its last fragment.
            Log.recording.error("Stopping the recording failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            let partial = await session.recorder.currentStatistics()
            let salvagedTelemetry = await salvageTelemetry(session, snapshot: snapshot, partial: partial)
            await keep(
                session.draft, plan: session.plan, displayID: session.plan.display.id, writer: nil,
                telemetry: salvagedTelemetry, interruption: interruption
            )
        }
    }

    private func finalizeTelemetry(_ session: Session, snapshot: StoppedTelemetry, statistics: RecordingWriter.Statistics) async -> StudioTelemetry? {
        var raw = snapshot.raw
        if let recorder = session.camera {
            raw?.camera = await finishCamera(recorder, screen: statistics, changes: snapshot.fills, bubble: snapshot.bubble)
        }
        if session.cameraWanted, raw?.camera == nil {
            Log.recording.error("The camera showed but wasn't recorded")
            raw?.cameraFailed = true
        }
        // What the pointer did, moved onto the movie's timeline: from its first frame, pauses cut out.
        let telemetry = raw.map { raw in
            raw.retimed(
                start: statistics.start?.seconds ?? 0, pauses: statistics.pauses.map { $0.start.seconds...$0.end.seconds },
                movieDuration: statistics.duration.seconds
            )
        }
        if let telemetry, let checkpointer = session.checkpointer {
            let finalDraft = StudioDraftTelemetry(
                telemetry: telemetry, isRetimed: true,
                movieStart: statistics.start?.seconds ?? snapshot.movieStart,
                pauses: statistics.pauses.map { .init(start: $0.start.seconds, end: $0.end.seconds) },
                cameraStart: snapshot.cameraStart, cameraFills: snapshot.fills, cameraBubble: snapshot.bubble,
                cameraWanted: session.cameraWanted, showsClicks: session.plan.choices.showsClicks,
                showsKeystrokes: session.plan.choices.showsKeystrokes, showsCursor: session.plan.showsCursor
            )
            try? await checkpointer.saveFinal(finalDraft, to: session.draft.telemetryURL)
        }
        return telemetry
    }

    private func discardEmptyRecording(_ session: Session, interruption: Interruption?) async {
        Log.recording.notice("Nothing was recorded")
        await session.checkpointer?.cancel()
        await session.camera?.cancel()
        drafts.remove(session.draft)
        if let interruption {
            presentInterruptionNoFrames(interruption)
        } else {
            notice.show(String(localized: "Recording stopped before the first frame. No recording was saved."), near: NSEvent.mouseLocation)
        }
    }

    private func salvageTelemetry(_ session: Session, snapshot: StoppedTelemetry, partial: RecordingWriter.Statistics) async -> StudioTelemetry? {
        guard var raw = snapshot.raw else {
            await session.camera?.cancel()
            return nil
        }
        await salvageCamera(session, into: &raw, snapshot: snapshot, partial: partial)
        let partialPauses = partial.pauses.isEmpty
            ? snapshot.pauses
            : partial.pauses.map { StudioDraftTelemetry.Pause(start: $0.start.seconds, end: $0.end.seconds) }
        let hasCamera = raw.camera != nil && FileManager.default.fileExists(atPath: session.draft.cameraURL.path(percentEncoded: false))
        let draftTelemetry = StudioDraftTelemetry(
            telemetry: raw, isRetimed: false,
            movieStart: partial.start?.seconds ?? snapshot.movieStart,
            pauses: partialPauses,
            cameraStart: raw.camera?.start ?? snapshot.cameraStart,
            cameraFills: snapshot.fills, cameraBubble: snapshot.bubble,
            cameraWanted: session.cameraWanted, showsClicks: session.plan.choices.showsClicks,
            showsKeystrokes: session.plan.choices.showsKeystrokes, showsCursor: session.plan.showsCursor
        )
        let retimed = draftTelemetry.resolvedTelemetry(movieDuration: partial.duration.seconds, hasCameraFile: hasCamera)
        if let checkpointer = session.checkpointer {
            var persisted = draftTelemetry
            persisted.telemetry = retimed
            persisted.isRetimed = true
            try? await checkpointer.saveFinal(persisted, to: session.draft.telemetryURL)
        }
        return retimed
    }

    private func salvageCamera(
        _ session: Session, into raw: inout StudioTelemetry, snapshot: StoppedTelemetry, partial: RecordingWriter.Statistics
    ) async {
        if let recorder = session.camera {
            if partial.start != nil {
                raw.camera = await finishCamera(recorder, screen: partial, changes: snapshot.fills, bubble: snapshot.bubble)
            } else {
                await recorder.cancel()
            }
        }
        if session.cameraWanted, raw.camera == nil {
            raw.cameraFailed = true
        }
    }

    // MARK: Keeping

    /// How `keep(_:...)` finished a draft, for launch recovery notices.
    private enum KeepOutcome {
        case studio
        case studioWithoutTelemetry
        case plain
        case failed
    }

    /// Finishes a draft into an MP4, or makes it into a GIF, and keeps it: history, clipboard, card. A draft
    /// that cannot be finished — or whose Studio sidecar assets only partly saved — stays in the drafts folder,
    /// where the next launch tries again.
    @discardableResult
    private func keep(
        _ draft: RecordingDrafts.Draft, plan: Plan?, displayID: CGDirectDisplayID, writer: RecordingWriter.Statistics?,
        telemetry: StudioTelemetry? = nil, interruption: Interruption? = nil,
        copiesToClipboard: Bool = true, isRecovery: Bool = false
    ) async -> KeepOutcome {
        let probe = LatencyProbe("recording.keep")
        let output = draft.info?.output ?? .video
        let destination = draft.movieURL.deletingPathExtension().appendingPathExtension(output == .gif ? "gif" : "mp4")
        do {
            let file = try await makeFile(of: draft, as: output, at: destination)
            let (resolvedTelemetry, recoveredDraftTelemetry) = await recordingTelemetry(for: draft, output: output, file: file, supplied: telemetry)
            if let resolvedTelemetry {
                try await keepStudioRecording(
                    draft, file: file, plan: plan, displayID: displayID, resolvedTelemetry: resolvedTelemetry,
                    recoveredDraftTelemetry: recoveredDraftTelemetry, interruption: interruption, isRecovery: isRecovery, probe: probe
                )
                return .studio
            }
            let entry = try await deliver(
                file, startedAt: draft.info?.startedAt ?? .now, appName: draft.info?.appName ?? plan?.appName,
                pixelsPerPoint: draft.info?.pixelsPerPoint, displayID: displayID, countsAsRecording: plan != nil,
                copiesToClipboard: copiesToClipboard
            )
            drafts.remove(draft)
            probe.end()
            Log.recording.notice("Kept a recording of \(file.duration, format: .fixed(precision: 2), privacy: .public) s, \(file.pixelWidth, privacy: .public)x\(file.pixelHeight, privacy: .public), \(file.byteCount, privacy: .public) bytes as \(entry.fileName, privacy: .private)\(writer.map { ", \($0.framesWritten) frames written, \($0.framesDropped) dropped" } ?? "", privacy: .public)")
            if let interruption {
                presentInterruptionKept(interruption, keptDuration: file.duration)
            } else if !isRecovery {
                VoiceOver.announce(output == .gif ? String(localized: "GIF made.") : String(localized: "Recording stopped."))
            }
            return output == .studio ? .studioWithoutTelemetry : .plain
        } catch {
            reportKeepFailure(error, destination: destination, interruption: interruption, plan: plan, isRecovery: isRecovery)
            return .failed
        }
    }

    private func recordingTelemetry(
        for draft: RecordingDrafts.Draft, output: RecordingOutput, file: KeptFile, supplied: StudioTelemetry?
    ) async -> (StudioTelemetry?, StudioDraftTelemetry?) {
        guard supplied == nil, output == .studio,
              let data = try? Data(contentsOf: draft.telemetryURL),
              let savedDraft = try? JSONDecoder().decode(StudioDraftTelemetry.self, from: data)
        else { return (supplied, nil) }
        let hasCamera = await RecordingDrafts.hasReadableVideo(at: draft.cameraURL)
        return (savedDraft.resolvedTelemetry(movieDuration: file.duration, hasCameraFile: hasCamera), savedDraft)
    }

    private func keepStudioRecording(
        _ draft: RecordingDrafts.Draft, file: KeptFile, plan: Plan?, displayID: CGDirectDisplayID, resolvedTelemetry: StudioTelemetry,
        recoveredDraftTelemetry: StudioDraftTelemetry?, interruption: Interruption?, isRecovery: Bool, probe: LatencyProbe
    ) async throws {
        // Studio: no card or clipboard yet; they come with the first movie exported from its window.
        let entry = try history.add(
            movingFileAt: file.url, name: fileName(startedAt: draft.info?.startedAt ?? .now, appName: draft.info?.appName ?? plan?.appName),
            kind: .recording, pixelWidth: file.pixelWidth, pixelHeight: file.pixelHeight, appName: draft.info?.appName ?? plan?.appName,
            duration: file.duration, pixelsPerPoint: draft.info?.pixelsPerPoint
        )
        let releaseDelivery = acquireDeliveryLease?(entry.id)
        preparingStudio.insert(entry.id)
        defer {
            preparingStudio.remove(entry.id)
            releaseWindowIfClosed(entry.id)
            releaseDelivery?()
        }
        let keptDraft = linkStudioDraft(draft, to: entry)
        var project = StudioProject(
            zooms: AutoZoom.zooms(for: resolvedTelemetry, duration: file.duration),
            showsCursor: plan?.showsCursor ?? recoveredDraftTelemetry?.showsCursor ?? true
        )
        project.cursor.showsClicks = plan?.choices.showsClicks ?? recoveredDraftTelemetry?.showsClicks ?? true
        project.showsKeys = plan?.choices.showsKeystrokes ?? recoveredDraftTelemetry?.showsKeystrokes ?? true
        project.keystrokeMode = resolvedTelemetry.keystrokeMode ?? .all
        project.camera = resolvedTelemetry.camera?.bubble ?? StudioProject.Camera()
        await keepStudioSounds(from: keptDraft.movieURL, for: entry)
        // Linked to the history, the draft needs its movie no longer; unlinked, recovery keeps it again from the movie.
        if keptDraft.info?.keptHistoryID != nil { try? FileManager.default.removeItem(at: keptDraft.movieURL) }
        let saveResult = saveStudioProject(resolvedTelemetry, project: project, camera: keptDraft.cameraURL, for: entry)
        preserveIncompleteDraft(keptDraft, for: entry, saveResult: saveResult, resolvedTelemetry: resolvedTelemetry, project: project)
        studioDisplays[entry.id] = displayID
        if plan != nil { onRecordingCompleted?() }
        onKept?(entry)
        probe.end()
        if let interruption { presentInterruptionKept(interruption, keptDuration: file.duration) }
        await openKeptStudio(entry, project: project, saveResult: saveResult, isRecovery: isRecovery)
    }

    private func linkStudioDraft(_ draft: RecordingDrafts.Draft, to entry: HistoryItem) -> RecordingDrafts.Draft {
        let keptMovie = RecordingDrafts.Info.KeptMovie.measure(at: history.fileURL(for: entry))
        var keptDraft = draft
        do {
            // The draft's movie stays until its sounds are kept apart: it is the only copy with them in tracks of their own.
            keptDraft = try drafts.markKeptInHistory(draft, historyID: entry.id, keptMovie: keptMovie, removingMovie: false)
        } catch {
            Log.recording.error("Recording kept history id on draft \(draft.id.uuidString, privacy: .public) failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
        }
        return keptDraft
    }

    private func preserveIncompleteDraft(
        _ keptDraft: RecordingDrafts.Draft, for entry: HistoryItem, saveResult: StudioProjectSaveResult, resolvedTelemetry: StudioTelemetry,
        project: StudioProject
    ) {
        if saveResult.isComplete {
            drafts.remove(keptDraft)
            return
        }
        let hasRetimedDraft: Bool = {
            guard let data = try? Data(contentsOf: keptDraft.telemetryURL),
                  let existing = try? JSONDecoder().decode(StudioDraftTelemetry.self, from: data)
            else { return false }
            return existing.isRetimed
        }()
        if !hasRetimedDraft {
            let fallback = StudioDraftTelemetry(
                telemetry: resolvedTelemetry, isRetimed: true,
                cameraBubble: project.camera,
                cameraWanted: saveResult.expectedCamera || resolvedTelemetry.cameraFailed == true,
                showsClicks: project.cursor.showsClicks, showsKeystrokes: project.showsKeys, showsCursor: project.showsCursor
            )
            try? JSONEncoder().encode(fallback).write(to: keptDraft.telemetryURL, options: .atomic)
        }
        Log.recording.error("Studio project only partly saved (camera \(saveResult.savedCamera, privacy: .public)/\(saveResult.expectedCamera, privacy: .public), telemetry \(saveResult.savedTelemetry, privacy: .public), project \(saveResult.savedProject, privacy: .public)); keeping draft \(keptDraft.id.uuidString, privacy: .public) for recovery into history \(entry.id.uuidString, privacy: .public)")
    }

    private func openKeptStudio(_ entry: HistoryItem, project: StudioProject, saveResult: StudioProjectSaveResult, isRecovery: Bool) async {
        if !saveResult.isComplete {
            presentPartialStudioSaveAlert(saveResult)
        }
        if saveResult.savedTelemetry {
            if !isRecovery {
                VoiceOver.announce(String(localized: "Recording stopped. Opening Studio."))
            }
            await beginOpeningStudio(entry, shows: true, fallback: project)?.value
        } else {
            makeWindow(for: entry).show()
        }
    }

    private func reportKeepFailure(_ error: any Error, destination: URL, interruption: Interruption?, plan: Plan?, isRecovery: Bool) {
        try? FileManager.default.removeItem(at: destination)
        Log.recording.error("Keeping the recording failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
        if let interruption {
            presentInterruptionKeepFailed(interruption)
        } else if plan != nil {
            presentWarning(
                title: String(localized: "Recording Couldn’t Be Kept"),
                message: String(localized: "The recording couldn’t be kept. OhMyShot will try again next time it starts.")
            )
        } else if !isRecovery {
            NSSound.beep()
            let message = String(localized: "The recording couldn’t be kept. OhMyShot will try again next time it starts.")
            notice.show(message, near: NSEvent.mouseLocation)
        }
    }

    /// Keeps what the pointer did beside a Studio recording, in its project folder, for the Studio window,
    /// and the camera's movie when there is one. Returns per-asset outcomes so the caller keeps the draft
    /// intact whenever any asset fails to save.
    func saveStudioProject(
        _ telemetry: StudioTelemetry, project: StudioProject, camera: URL? = nil, for entry: HistoryItem
    ) -> StudioProjectSaveResult {
        let folder = history.studioURL(for: entry)
        let result = StudioProjectStorage.save(telemetry: telemetry, project: project, cameraURL: camera, to: folder)
        if result.isComplete {
            Log.recording.notice("Kept a Studio project: \(telemetry.samples.count, privacy: .public) pointer readings, \(telemetry.cursors.count, privacy: .public) cursor(s), \(telemetry.clicks.count, privacy: .public) click(s), \(telemetry.keys.count, privacy: .public) key(s)\(telemetry.camera.map { String(format: ", the camera from %.2f s, filling %d time(s)", $0.start, $0.fills.count) } ?? "", privacy: .public)")
        } else {
            Log.recording.error("Keeping the Studio project failed: \(result.errorDescription ?? "unknown error", privacy: .private)")
        }
        return result
    }

    /// Keeps the system's sound and the microphone of a Studio recording, from `movie` (its draft, where they are
    /// tracks of their own), each in a file of its own in its project folder, so Studio sets how loud each plays. The
    /// history's movie has them mixed into one, which every player plays; without these files Studio plays that.
    private func keepStudioSounds(from movie: URL, for entry: HistoryItem) async {
        do {
            let kept = try await StudioSound.keep(from: movie, in: history.studioURL(for: entry))
            Log.recording.notice("Kept \(kept.count, privacy: .public) Studio sound(s) apart")
        } catch {
            Log.recording.error("Keeping a Studio recording's sounds apart failed; Studio plays them as one: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Disk space and interruption alerts

    func ensureDiskSpaceToStart() -> Bool {
        guard case .insufficient(let available, let required) = drafts.checkDiskSpace(requiring: RecordingDrafts.minimumFreeBytesToStart) else {
            return true
        }
        presentInsufficientDiskSpaceToStart(available: available, required: required)
        return false
    }

    func presentInsufficientDiskSpaceToStart(available: Int64, required: Int64) {
        Log.recording.error("Not enough disk space to start recording: \(available, privacy: .public) bytes available, \(required, privacy: .public) required")
        let availableText = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
        let requiredText = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
        presentWarning(
            title: String(localized: "Not Enough Disk Space to Record"),
            message: String(localized: "Recording needs at least \(requiredText) of free disk space, and only \(availableText) is available. Free up space and try again.")
        )
    }

    private func presentInterruptionKept(_ interruption: Interruption, keptDuration: TimeInterval) {
        let keptTime = RecordingControlBar.format(.seconds(max(0, keptDuration)))
        switch interruption {
        case .streamStopped(let stoppedAt, let reason):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped Unexpectedly"),
                message: String(localized: "Screen sharing stopped at \(stoppedTime). The recording up to \(keptTime) was kept.\n\n\(reason)")
            )
        case .writerFailed(let stoppedAt, _):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped Unexpectedly"),
                message: String(localized: "Writing the recording failed at \(stoppedTime). The recording up to \(keptTime) was kept.")
            )
        case .lowDiskSpace(let stoppedAt):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped — Disk Space Low"),
                message: String(localized: "Recording stopped at \(stoppedTime) because disk space ran low. The recording up to \(keptTime) was kept.")
            )
        }
    }

    private func presentInterruptionNoFrames(_ interruption: Interruption) {
        switch interruption {
        case .streamStopped(_, let reason):
            presentWarning(
                title: String(localized: "Recording Stopped Unexpectedly"),
                message: String(localized: "Screen sharing stopped before the first frame. No recording was saved.\n\n\(reason)")
            )
        case .writerFailed(let stoppedAt, _):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped Unexpectedly"),
                message: String(localized: "Writing the recording failed at \(stoppedTime) before any frames were saved.")
            )
        case .lowDiskSpace(let stoppedAt):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped — Disk Space Low"),
                message: String(localized: "Recording stopped at \(stoppedTime) because disk space ran low before any frames were saved.")
            )
        }
    }

    private func presentInterruptionKeepFailed(_ interruption: Interruption) {
        switch interruption {
        case .streamStopped(let stoppedAt, let reason):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped Unexpectedly"),
                message: String(localized: "Screen sharing stopped at \(stoppedTime). OhMyShot kept the unfinished recording and will try again next time it starts.\n\n\(reason)")
            )
        case .writerFailed(let stoppedAt, _):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped Unexpectedly"),
                message: String(localized: "Writing the recording failed at \(stoppedTime), and the recording couldn’t be finished yet. OhMyShot kept the draft and will try again next time it starts.")
            )
        case .lowDiskSpace(let stoppedAt):
            let stoppedTime = RecordingControlBar.format(stoppedAt)
            presentWarning(
                title: String(localized: "Recording Stopped — Disk Space Low"),
                message: String(localized: "Recording stopped at \(stoppedTime) because disk space ran low, and the recording couldn’t be finished yet. Free up space — OhMyShot kept the draft and will try again next time it starts.")
            )
        }
    }

    private func presentPartialStudioSaveAlert(_ result: StudioProjectSaveResult) {
        var kept = [String(localized: "screen recording")]
        var missing: [String] = []
        if result.expectedCamera {
            if result.savedCamera { kept.append(String(localized: "camera video")) }
            else { missing.append(String(localized: "camera video")) }
        }
        if result.savedTelemetry { kept.append(String(localized: "pointer and zoom data")) }
        else { missing.append(String(localized: "pointer and zoom data")) }
        if result.savedProject { kept.append(String(localized: "Studio project settings")) }
        else { missing.append(String(localized: "Studio project settings")) }
        let keptList = ListFormatter.localizedString(byJoining: kept)
        let missingList = ListFormatter.localizedString(byJoining: missing)
        presentWarning(
            title: String(localized: "Studio Recording Partially Saved"),
            message: String(localized: "Kept: \(keptList)\nNot saved: \(missingList)\n\nOhMyShot kept the recording draft and will try again next time it starts.")
        )
    }

    private func presentWarning(title: String, message: String) {
        NSSound.beep()
        VoiceOver.announce("\(title) \(message)")
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    /// Keeps a clip saved from the replay as a stopped recording is kept: history, clipboard, card. Named for
    /// when it began and the app in front now. A replay has no draft to be kept from again, and its seconds are gone from
    /// the buffer, so a clip History can't take goes to the export folder under that name instead, as Save would save it
    /// (`.folder`); one that can't go there either stays where it is, and the error is thrown.
    func keepReplay(_ movie: RecordingFinisher.Movie, savedAt: Date, displayID: CGDirectDisplayID, pixelsPerPoint: Double?) async throws -> HistoryStore.Moved {
        let startedAt = savedAt.addingTimeInterval(-movie.duration)
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName
        let moved = try history.add(
            movingFileAt: movie.url, name: fileName(startedAt: startedAt, appName: appName), kind: .recording, pixelWidth: movie.pixelWidth,
            pixelHeight: movie.pixelHeight, appName: appName, duration: movie.duration, pixelsPerPoint: pixelsPerPoint,
            orSavingInto: settings.exportDirectory
        )
        guard case .history(let entry) = moved else { return moved }
        let releaseDelivery = acquireDeliveryLease?(entry.id)
        defer { releaseDelivery?() }
        onRecordingCompleted?()
        await present(entry, displayID: displayID)
        onKept?(entry)
        return moved
    }

    /// A recording's name, from the file name pattern. A recording is the one file it will ever be, so it takes its
    /// number now (a screenshot takes one when a copy is saved), and its saved copy keeps the name.
    private func fileName(startedAt: Date, appName: String?) -> String {
        settings.reserveFileName(date: startedAt, appName: appName, windowTitle: nil).name
    }

    /// Moves a made file into the history and hands it on as a capture is: copied, saved when Settings
    /// says so, and given a card.
    func deliver(
        _ file: KeptFile, startedAt: Date, appName: String?, pixelsPerPoint: Double?, displayID: CGDirectDisplayID,
        countsAsRecording: Bool = false, copiesToClipboard: Bool = true
    ) async throws -> HistoryItem {
        let name = fileName(startedAt: startedAt, appName: appName)
        let entry = try history.add(
            movingFileAt: file.url, name: name, kind: .recording, pixelWidth: file.pixelWidth, pixelHeight: file.pixelHeight,
            appName: appName, duration: file.duration, pixelsPerPoint: pixelsPerPoint
        )
        let releaseDelivery = acquireDeliveryLease?(entry.id)
        defer { releaseDelivery?() }
        if countsAsRecording { onRecordingCompleted?() }
        await present(entry, displayID: displayID, copiesToClipboard: copiesToClipboard)
        onKept?(entry)
        return entry
    }

    private func makeFile(of draft: RecordingDrafts.Draft, as output: RecordingOutput, at destination: URL) async throws -> KeptFile {
        switch output {
        case .video, .studio:
            let movie = try await RecordingFinisher.finish(draft.movieURL, to: destination)
            return KeptFile(url: movie.url, pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight, duration: movie.duration, byteCount: movie.byteCount)
        case .gif:
            VoiceOver.announce(String(localized: "Making the GIF."))
            // As large as things were on screen: half the pixels of a Retina recording.
            let options = GIFMaker.Options(framesPerSecond: settings.recordingGIFFrameRate, scale: 1 / max(draft.info?.pixelsPerPoint ?? 1, 1))
            let probe = LatencyProbe("recording.gif")
            let gif = try await GIFMaker.make(from: draft.movieURL, to: destination, options: options) { [weak self] fraction in
                Task { @MainActor in self?.showMaking(fraction) }
            }
            probe.end()
            Log.recording.notice("Made a GIF of \(gif.frameCount, privacy: .public) frames at \(options.framesPerSecond, privacy: .public) fps")
            return KeptFile(url: gif.url, pixelWidth: gif.pixelWidth, pixelHeight: gif.pixelHeight, duration: gif.duration, byteCount: gif.byteCount)
        }
    }

    /// Finishes what a crash or a forced quit left in the drafts folder: Studio drafts with saved telemetry
    /// restore as Studio projects; plain recordings restore without overwriting the user's clipboard on launch.
    /// A partial Studio draft whose movie is already in History retries only its missing Studio assets into
    /// that entry. A leftover movie verified as unreadable is removed once it is a week old.
    func recoverLeftovers() {
        let leftovers = drafts.leftovers(excluding: Set([session?.draft.id].compactMap(\.self)))
        guard !leftovers.isEmpty else { return }
        Log.recording.notice("Finishing \(leftovers.count, privacy: .public) recording(s) left from before")
        let displayID = displays.layout.primary?.id ?? 0
        finishing += 1
        Task {
            defer { finished() }
            var counts = RecoveryCounts()
            for draft in leftovers {
                await recoverLeftover(draft, on: displayID, counts: &counts)
            }
            showRecoveryNotice(counts)
        }
    }

    private func recoverLeftover(_ draft: RecordingDrafts.Draft, on displayID: CGDirectDisplayID, counts: inout RecoveryCounts) async {
        if let historyID = draft.info?.keptHistoryID {
            if await recoverPartialStudioDraft(draft, historyID: historyID) { counts.studio += 1 }
            return
        }
        let makesGIF = draft.info?.output == .gif
        if makesGIF {
            makingGIFs += 1
            showStatusAfterRecording()
        }
        let outcome = await keep(
            draft, plan: nil, displayID: displayID, writer: nil,
            copiesToClipboard: false, isRecovery: true
        )
        countRecovery(outcome, in: &counts)
        if makesGIF { madeGIF() }
        if await drafts.pruneIfExpiredAndUnreadable(draft) {
            Log.recording.notice("Removed unreadable draft \(draft.id.uuidString, privacy: .public) older than a week")
        }
    }

    private func countRecovery(_ outcome: KeepOutcome, in counts: inout RecoveryCounts) {
        switch outcome {
        case .studio: counts.studio += 1
        case .studioWithoutTelemetry: counts.withoutTelemetry += 1
        case .plain: counts.plain += 1
        case .failed: break
        }
    }

    private func showRecoveryNotice(_ counts: RecoveryCounts) {
        if counts.withoutTelemetry > 0 {
            notice.show(String(localized: "Recovered recording restored without Studio pointer data."), near: NSEvent.mouseLocation)
        } else if counts.studio > 0, counts.plain == 0 {
            notice.show(String(localized: "Recovered Studio recording restored."), near: NSEvent.mouseLocation)
        } else if counts.studio + counts.plain > 0 {
            notice.show(String(localized: "Recovered recording restored."), near: NSEvent.mouseLocation)
        }
    }

    @discardableResult
    private func recoverPartialStudioDraft(_ draft: RecordingDrafts.Draft, historyID: UUID) async -> Bool {
        let outcome = await StudioProjectStorage.recoverMissingAssets(
            forHistoryID: historyID,
            telemetryURL: draft.telemetryURL,
            cameraURL: draft.cameraURL,
            in: history,
            expectedMovieByteCount: draft.info?.keptMovie?.byteCount,
            expectedMovieModifiedAt: draft.info?.keptMovie?.modifiedAt,
            hasReadableVideo: RecordingDrafts.hasReadableVideo(at:)
        )
        switch outcome {
        case .completed:
            if let entry = history.item(id: historyID), !StudioSound.areKept(in: history.studioURL(for: entry)) {
                await keepStudioSounds(from: draft.movieURL, for: entry)
            }
            drafts.remove(draft)
            Log.recording.notice("Finished recovering Studio assets for history \(historyID.uuidString, privacy: .public)")
            return true
        case .incomplete(let result):
            Log.recording.error("Recovering Studio assets for history \(historyID.uuidString, privacy: .public) still incomplete: \(result.errorDescription ?? "unknown error", privacy: .private)")
            return false
        case .movieReplaced:
            drafts.remove(draft)
            Log.recording.notice("Dropped Studio draft \(draft.id.uuidString, privacy: .public) for history \(historyID.uuidString, privacy: .public) because the kept movie was replaced")
            return false
        case .discarded:
            drafts.remove(draft)
            Log.recording.notice("Removed orphaned Studio draft \(draft.id.uuidString, privacy: .public) for history \(historyID.uuidString, privacy: .public)")
            return false
        }
    }
}
