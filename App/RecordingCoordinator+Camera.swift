import AppKit
import AVFoundation
import OMSCapture
import OMSCore
import OMSRecording
import OMSStudio
import OMSUI
import OSLog

extension RecordingCoordinator {
    /// For a Studio recording with the camera showing: starts recording the camera into a movie beside the
    /// draft's, and notes how its bubble looks and whether it fills what is recorded. Nil when the camera
    /// isn't showing or can't be recorded; the recording goes on without it.
    func recordCamera(for plan: Plan, into draft: RecordingDrafts.Draft) async -> CameraRecorder? {
        guard camera.isShowing, let dimensions = camera.cameraDimensions, dimensions.width > 0, dimensions.height > 0 else { return nil }
        do {
            let recorder = try CameraRecorder(
                url: draft.cameraURL, width: Int(dimensions.width), height: Int(dimensions.height), clock: camera.cameraClock,
                onFirstFrame: { [weak self] time in
                    Task { @MainActor [weak self] in
                        self?.cameraStartHostTime = time.seconds
                        self?.checkpointTelemetry()
                    }
                }
            )
            guard await camera.attach(recorder.output) else {
                Log.recording.error("The camera's frames couldn't be taken; recording without it")
                await recorder.cancel()
                return nil
            }
            recorder.unmirror()
            let style = plan.choices.cameraStyle
            let area = Self.area(of: plan)
            let bubble = camera.bubbleFrame ?? area
            cameraBubble = StudioProject.Camera(
                shape: style.shape == .circle ? .circle : .roundedSquare, size: Double(style.size.points),
                corner: Self.cameraCorner(of: bubble, in: area), mirrored: style.mirrored
            )
            cameraFills = [(Self.hostSeconds(), camera.isFilling)]
            camera.onFillChange = { [weak self] fills in
                guard let self else { return }
                self.cameraFills.append((Self.hostSeconds(), fills))
                if let session = self.session {
                    self.syncCameraBubbleCorner(for: session.plan, recorded: session.source.frame)
                }
                self.checkpointTelemetry()
            }
            return recorder
        } catch {
            Log.recording.error("The camera couldn't be recorded: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private static func cameraCorner(of bubble: CGRect, in area: CGRect) -> StudioProject.Camera.Corner {
        let left = bubble.midX < area.midX
        let bottom = bubble.midY < area.midY
        return bottom ? (left ? .bottomLeft : .bottomRight) : (left ? .topLeft : .topRight)
    }

    /// Updates `cameraBubble.corner` from the live camera bubble's current position so dragging the bubble
    /// during a Studio recording is reflected in the Studio project (and in crash-recovery checkpoints).
    @discardableResult
    func syncCameraBubbleCorner(for plan: Plan, recorded: CGRect?) -> Bool {
        guard !camera.isFilling, let bubble = camera.bubbleFrame else { return false }
        let corner = Self.cameraCorner(of: bubble, in: Self.area(of: plan, recorded: recorded))
        guard corner != cameraBubble.corner else { return false }
        cameraBubble.corner = corner
        return true
    }

    /// Stops listening to the camera and throws its movie away.
    func endCameraRecording(_ recorder: CameraRecorder?) async {
        guard let recorder else { return }
        camera.onFillChange = nil
        camera.detach(recorder.output)
        await recorder.cancel()
    }

    /// Finishes the camera's movie where the screen's ended, and says where it begins and when it filled
    /// what was recorded, in host seconds; nil when the camera sent nothing.
    func finishCamera(
        _ recorder: CameraRecorder, screen: RecordingWriter.Statistics, changes: [StudioDraftTelemetry.CameraFillChange], bubble: StudioProject.Camera
    ) async -> StudioTelemetry.Camera? {
        let start = screen.start ?? .zero
        let paused = screen.pauses.reduce(CMTime.zero) { $0 + $1.duration }
        let end = start + screen.duration + paused
        guard let statistics = try? await recorder.finish(at: end), let cameraStart = statistics.start else { return nil }
        let fills = cameraFillIntervals(changes, endingAt: end.seconds)
        return StudioTelemetry.Camera(start: cameraStart.seconds, fills: fills, bubble: bubble)
    }

    private func cameraFillIntervals(_ changes: [StudioDraftTelemetry.CameraFillChange], endingAt end: Double) -> [ClosedRange<Double>] {
        var fills: [ClosedRange<Double>] = []
        var since: Double?
        for change in changes {
            if change.fills {
                if since == nil { since = change.time }
                continue
            }
            guard let began = since else { continue }
            if change.time > began { fills.append(began...change.time) }
            since = nil
        }
        if let began = since, end > began { fills.append(began...end) }
        return fills
    }

    /// The host clock's time now, in seconds: the clock recordings' samples are stamped with.
    private static func hostSeconds() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    /// Shows the camera's bubble at the corner of what `plan` records when the camera is chosen, or hides
    /// it. Plain window recordings exclude the camera, while Studio window recordings composite `camera.mov`
    /// independently of ScreenCaptureKit's window filter.
    func showCamera(for plan: Plan) {
        if case .window = plan.target, plan.choices.output != .studio {
            return camera.hide()
        }
        // Without access or a camera, nothing shows: a bubble with no picture would be recorded as a blank disc.
        guard plan.choices.camera, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            return camera.hide()
        }
        if !camera.isShowing, Cameras.available().devices.isEmpty {
            Log.recording.notice("No camera to show")
            return camera.hide()
        }
        camera.show(camera: plan.choices.cameraID, style: plan.choices.cameraStyle, in: Self.area(of: plan))
    }

    func detachCameraNow(_ recorder: CameraRecorder?) {
        guard let recorder else { return }
        camera.onFillChange = nil
        camera.detach(recorder.output)
    }
}
