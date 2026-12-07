import AppKit
import OMSCore
import OMSDesign
import SwiftUI

/// Live playback state sampled while the Movie Inspector is visible.
struct RecordingPlaybackSnapshot: Equatable {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var rate: Float = 0
    var displaySizeText: String = ""

    var formattedCurrentTime: String {
        let now = VideoInspectorInfo.formatDuration(max(currentTime, 0))
        if duration > 0 {
            return "\(now) / \(VideoInspectorInfo.formatDuration(duration))"
        }
        return now
    }

    var isPlaying: Bool {
        abs(rate) > 0.001
    }

    var formattedRate: String {
        guard isPlaying else { return String(localized: "Paused", bundle: .module) }
        let rounded = Double(rate).formatted(.number.precision(.fractionLength(0...2)))
        return "\(rounded)×"
    }
}

/// QuickTime Player-style Movie Inspector showing live playback info, file metadata, and video/audio track details.
struct VideoInspectorInfoView: View {
    let info: VideoInspectorInfo?
    let playback: RecordingPlaybackSnapshot?
    let isLoading: Bool
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?

    var body: some View {
        Form {
            if let playback {
                Section {
                    inspectorRow(String(localized: "Current Time", bundle: .module)) {
                        Text(verbatim: playback.formattedCurrentTime)
                            .monospacedDigit()
                    }
                    if !playback.displaySizeText.isEmpty {
                        inspectorRow(String(localized: "Current Size", bundle: .module)) {
                            Text(verbatim: playback.displaySizeText)
                                .monospacedDigit()
                        }
                    }
                    inspectorRow(String(localized: "Playback", bundle: .module)) {
                        Text(verbatim: playback.formattedRate)
                            .monospacedDigit()
                    }
                } header: {
                    Text("Playback", bundle: .module)
                }
            }

            if let info {
                Section {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Text(verbatim: info.sourceLabel)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .help(info.sourceLabel)
                            if let revealURL = revealableURL(for: info) {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([revealURL])
                                } label: {
                                    Image(systemName: "arrow.forward.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(Text("Reveal in Finder", bundle: .module))
                                .accessibilityLabel(Text("Reveal in Finder", bundle: .module))
                            }
                        }
                    } label: {
                        Text("Source", bundle: .module)
                    }

                    inspectorRow(String(localized: "Format", bundle: .module)) {
                        Text(verbatim: info.containerFormat)
                    }
                    inspectorRow(String(localized: "File Size", bundle: .module)) {
                        Text(verbatim: info.formattedFileSize)
                            .monospacedDigit()
                    }
                    if info.duration > 0 {
                        inspectorRow(String(localized: "Duration", bundle: .module)) {
                            Text(verbatim: info.formattedDuration)
                                .monospacedDigit()
                        }
                    }
                    if let dataRate = info.formattedDataRate {
                        inspectorRow(String(localized: "Data Rate", bundle: .module)) {
                            Text(verbatim: dataRate)
                                .monospacedDigit()
                        }
                    }
                    if let frameCount = info.frameCount, frameCount > 0 {
                        inspectorRow(String(localized: "Frames", bundle: .module)) {
                            Text(verbatim: "\(frameCount)")
                                .monospacedDigit()
                        }
                    }
                } header: {
                    Text("General", bundle: .module)
                }

                if !info.videoTracks.isEmpty {
                    ForEach(Array(info.videoTracks.enumerated()), id: \.element.id) { index, track in
                        Section {
                            inspectorRow(String(localized: "Format", bundle: .module)) {
                                Text(verbatim: track.codec)
                            }
                            inspectorRow(String(localized: "Dimensions", bundle: .module)) {
                                Text(verbatim: track.dimensionsText)
                                    .monospacedDigit()
                            }
                            if track.isRotated {
                                inspectorRow(String(localized: "Encoded Size", bundle: .module)) {
                                    Text(verbatim: track.encodedDimensionsText)
                                        .monospacedDigit()
                                }
                            }
                            inspectorRow(String(localized: "Aspect Ratio", bundle: .module)) {
                                Text(verbatim: track.aspectRatio)
                                    .monospacedDigit()
                            }
                            if let fps = track.formattedFPS {
                                inspectorRow(String(localized: "Encoded FPS", bundle: .module)) {
                                    Text(verbatim: fps)
                                        .monospacedDigit()
                                }
                            }
                            if let rate = track.formattedDataRate {
                                inspectorRow(String(localized: "Data Rate", bundle: .module)) {
                                    Text(verbatim: rate)
                                        .monospacedDigit()
                                }
                            }
                            if let profile = track.colorProfile {
                                inspectorRow(String(localized: "Color Profile", bundle: .module)) {
                                    Text(verbatim: profile)
                                }
                            }
                        } header: {
                            if info.videoTracks.count == 1 {
                                Text("Video", bundle: .module)
                            } else {
                                Text("Video Track \(index + 1)", bundle: .module)
                            }
                        }
                    }
                }

                if info.audioTracks.isEmpty {
                    Section {
                        inspectorRow(String(localized: "Format", bundle: .module)) {
                            Text("None", bundle: .module)
                        }
                    } header: {
                        Text("Audio", bundle: .module)
                    }
                } else {
                    ForEach(Array(info.audioTracks.enumerated()), id: \.element.id) { index, track in
                        Section {
                            inspectorRow(String(localized: "Format", bundle: .module)) {
                                Text(verbatim: track.codec)
                            }
                            if let channels = track.channelDescription {
                                inspectorRow(String(localized: "Channels", bundle: .module)) {
                                    Text(verbatim: channels)
                                }
                            }
                            if let sampleRate = track.formattedSampleRate {
                                inspectorRow(String(localized: "Sample Rate", bundle: .module)) {
                                    Text(verbatim: sampleRate)
                                        .monospacedDigit()
                                }
                            }
                            if let bitDepth = track.formattedBitDepth {
                                inspectorRow(String(localized: "Bit Depth", bundle: .module)) {
                                    Text(verbatim: bitDepth)
                                        .monospacedDigit()
                                }
                            }
                            if let rate = track.formattedDataRate {
                                inspectorRow(String(localized: "Data Rate", bundle: .module)) {
                                    Text(verbatim: rate)
                                        .monospacedDigit()
                                }
                            }
                        } header: {
                            if info.audioTracks.count == 1 {
                                Text("Audio", bundle: .module)
                            } else {
                                Text("Audio Track \(index + 1)", bundle: .module)
                            }
                        }
                    }
                }

                Section {
                    Button {
                        copySummary(info.plainTextSummary)
                    } label: {
                        HStack {
                            Spacer()
                            Label {
                                copied ? Text("Copied", bundle: .module) : Text("Copy Details", bundle: .module)
                            } icon: {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            }
                            Spacer()
                        }
                    }
                }
            } else if isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                } header: {
                    Text("General", bundle: .module)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear {
            copiedReset?.cancel()
            copiedReset = nil
        }
    }

    private func inspectorRow<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View {
        LabeledContent {
            value()
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        } label: {
            Text(verbatim: title)
        }
    }

    private func revealableURL(for info: VideoInspectorInfo) -> URL? {
        if let sourceURL = info.sourceURL, FileManager.default.fileExists(atPath: sourceURL.path(percentEncoded: false)) {
            return sourceURL
        }
        if FileManager.default.fileExists(atPath: info.fileURL.path(percentEncoded: false)) {
            return info.fileURL
        }
        return nil
    }

    private func copySummary(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        copied = true
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

/// Trailing inspector sidebar in the recording window: switches between QuickTime-style Info and Wallpaper Machine-style
/// Color Adjustments & Image Filters (movies), or shows Info directly for GIFs.
struct RecordingInspectorPanel: View {
    @Bindable var model: RecordingWindowModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.isGIF {
                Picker(selection: Binding(
                    get: { model.inspectorTab },
                    set: { model.controller?.selectInspectorTab($0) }
                )) {
                    Text("Info", bundle: .module).tag(RecordingWindowModel.InspectorTab.info)
                    Text("Adjust", bundle: .module).tag(RecordingWindowModel.InspectorTab.adjust)
                } label: {
                    Text("Inspector", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider()
            }

            if model.isGIF || model.inspectorTab == .info {
                VideoInspectorInfoView(
                    info: model.inspectorInfo,
                    playback: model.isGIF ? nil : model.playback,
                    isLoading: model.isLoadingInspector
                )
            } else {
                VideoColorAdjustmentsView(model: model)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Wallpaper Machine-style Color Adjustments & Image Filters inspector tab for movies.
struct VideoColorAdjustmentsView: View {
    @Bindable var model: RecordingWindowModel
    @Environment(\.colorSchemeContrast) private var contrast

    private static let swatchEdge = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.35) : NSColor(white: 0, alpha: 0.16)
    })
    private static let swatchEdgeStrong = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.6) : NSColor(white: 0, alpha: 0.4)
    })

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { model.adjustments.isColorEnabled },
                    set: { enabled in
                        var next = model.adjustments
                        next.isColorEnabled = enabled
                        model.controller?.setAdjustments(next)
                    }
                )) {
                    Text("Color Adjustments", bundle: .module)
                }

                colorSlider(String(localized: "Brightness", bundle: .module), keyPath: \.brightness)
                colorSlider(String(localized: "Contrast", bundle: .module), keyPath: \.contrast)
                colorSlider(String(localized: "Saturation", bundle: .module), keyPath: \.saturation)
                colorSlider(String(localized: "Hue Shift", bundle: .module), keyPath: \.hueShift)
            } header: {
                Text("Color", bundle: .module)
            }

            Section {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                    spacing: 10
                ) {
                    ForEach(MediaImageFilter.allCases) { filter in
                        filterTile(filter)
                    }
                }
                .padding(.vertical, 2)

                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { model.adjustments.filterStrength },
                                set: { value in
                                    var next = model.adjustments
                                    next.filterStrength = value
                                    model.controller?.setAdjustments(next)
                                }
                            ),
                            in: MediaColorAdjustments.strengthRange
                        )
                        .labelsHidden()
                        .disabled(model.adjustments.filter == .none)
                        .accessibilityLabel(Text("Filter Strength", bundle: .module))
                        .accessibilityValue(Text(verbatim: "\(Int(model.adjustments.filterStrength.rounded()))%"))

                        Text(verbatim: "\(Int(model.adjustments.filterStrength.rounded()))%")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Text("Strength", bundle: .module)
                }
                .disabled(model.adjustments.filter == .none)
            } header: {
                Text("Image Filter", bundle: .module)
            }

            Section {
                Button {
                    model.controller?.setAdjustments(.identity)
                } label: {
                    HStack {
                        Spacer()
                        Text("Restore Defaults", bundle: .module)
                        Spacer()
                    }
                }
                .disabled(model.adjustments.isIdentity && !model.adjustments.isColorEnabled)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.busy != nil)
    }

    private func colorSlider(_ title: String, keyPath: WritableKeyPath<MediaColorAdjustments, Double>) -> some View {
        let value = model.adjustments[keyPath: keyPath]
        return LabeledContent {
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { model.adjustments[keyPath: keyPath] },
                        set: { newValue in
                            var next = model.adjustments
                            next.isColorEnabled = true
                            next[keyPath: keyPath] = newValue
                            model.controller?.setAdjustments(next)
                        }
                    ),
                    in: MediaColorAdjustments.sliderRange
                )
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(Text(verbatim: "\(Int(value.rounded()))"))

                Text(verbatim: "\(Int(value.rounded()))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            Text(verbatim: title)
        }
    }

    private func filterTile(_ filter: MediaImageFilter) -> some View {
        let selected = model.adjustments.filter == filter
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            var next = model.adjustments
            next.filter = filter
            model.controller?.setAdjustments(next)
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let thumbnail = model.filterThumbnails[filter] {
                        Image(decorative: thumbnail, scale: 2)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(nsColor: .quaternaryLabelColor)
                    }
                }
                .frame(height: 40)
                .frame(maxWidth: .infinity)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        selected ? Color.accentColor : (contrast == .increased ? Self.swatchEdgeStrong : Self.swatchEdge),
                        lineWidth: selected ? 2 : 1
                    )
                )

                Text(verbatim: filter.displayName)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: filter.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
