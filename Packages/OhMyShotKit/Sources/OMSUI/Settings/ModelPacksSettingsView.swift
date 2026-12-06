import AppKit
import OMSCore
import SwiftUI

/// Settings › Text › Model packs: what each pack the build offers is for, what of it is on this Mac, and its
/// download. Shown only when the build offers a pack.
///
/// The first download of a pack asks first, with the pack's license to read, where it comes from, and its size;
/// going on with a paused or failed one doesn't ask again. An installed pack's license can be read again.
struct ModelPacksRow: View {
    let center: ModelPackCenter
    @Bindable var settings: SettingsStore
    /// Its group's help, which it holds as the group's first row.
    var help: [HelpTopic] = []
    @State private var consenting: ModelPack?
    @State private var reading: ModelPack?
    @State private var removing: ModelPack?

    private var secondReadingActive: Bool {
        guard case .installed = center.state(of: ModelPackCatalog.ppocrV6Small) else { return false }
        return settings.isModelPackEnabled(ModelPackCatalog.ppocrV6Small.id)
    }

    private var activeMirror: String? {
        settings.modelPackMirrorURL.isEmpty ? nil : settings.modelPackMirrorURL
    }

    var body: some View {
        SettingsRow(String(localized: "Model packs", bundle: .module), help: help) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    if center.loadState != .loaded {
                        ProgressView(String(localized: "Checking installed model packs…", bundle: .module))
                            .controlSize(.small)
                            .padding(10)
                    }
                    ForEach(Array((center.loadState == .loaded ? center.packs : []).enumerated()), id: \.element.id) { index, pack in
                        if index > 0 { Divider() }
                        ModelPackRow(
                            pack: pack,
                            state: center.state(of: pack),
                            needsRepair: center.needsRepair(pack),
                            isEnabled: Binding(
                                get: { settings.isModelPackEnabled(pack.id) },
                                set: { settings.setModelPackEnabled($0, for: pack.id) }
                            ),
                            download: {
                                if case .available = center.state(of: pack) { consenting = pack } else { center.download(pack, customMirror: activeMirror) }
                            },
                            pause: { center.pause(pack) },
                            cancel: { center.cancel(pack) },
                            readLicense: { reading = pack },
                            remove: { removing = pack }
                        )
                    }
                }
                .frame(minWidth: 280, maxWidth: 360)
                .settingsWell()
                if secondReadingActive {
                    Toggle(isOn: $settings.usesSecondReadingInCaptureText) {
                        Text("Use \(ModelPackCatalog.ppocrV6Small.name) in Capture Text", bundle: .module)
                    }
                    .help(Text("Refines low-confidence text lines in Capture Text with the on-device second-reading pack.", bundle: .module))
                }
            }
        }
        .task { await center.refresh() }
        .sheet(item: $consenting) { pack in
            ModelPackConsent(pack: pack, center: center, settings: settings) { consenting = nil }
        }
        .sheet(item: $reading) { pack in
            ModelPackLicense(pack: pack, center: center) { reading = nil }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .debugOpenModelPackConsent)) { note in
            guard center.loadState == .loaded else { return }
            consenting = (note.userInfo?["id"] as? String).flatMap { id in center.packs.first { $0.id == id && center.state(of: $0) == .available } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .debugOpenModelPackLicense)) { note in
            reading = (note.userInfo?["id"] as? String).flatMap { id in center.packs.first { $0.id == id } }
        }
        #endif
        .confirmationDialog(
            removing.map { Text("Remove “\($0.name)”?", bundle: .module) } ?? Text(verbatim: ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { pack in
            Button(role: .destructive) {
                center.remove(pack)
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: { pack in
            // The L2 pack only reads beside Vision; without the formula pack, Capture Formula has nothing to read with; the
            // VLM pack only reads tables and charts in place of Vision's reading.
            if pack.id == ModelPackCatalog.ppFormulaNetPlusL.id {
                Text("Its \(ModelPackRow.size(pack.size)) are deleted from this Mac. Capture Formula is unavailable until it’s downloaded again.", bundle: .module)
            } else if pack.id == ModelPackCatalog.paddleOCRVL.id {
                Text("Its \(ModelPackRow.size(pack.size)) are deleted from this Mac. Tables and charts are read as plain text until it’s downloaded again.", bundle: .module)
            } else {
                Text("Its \(ModelPackRow.size(pack.size)) are deleted from this Mac. Text is read without it until it’s downloaded again.", bundle: .module)
            }
        }
    }

    /// Its part of its group's help: what a pack is, and where the packs come from, named as each pack names its host
    /// ("Hugging Face").
    static func help(center: ModelPackCenter) -> HelpTopic {
        var names: [String] = []
        for pack in center.packs where !names.contains(pack.host) { names.append(pack.host) }
        let hosts = names.formatted(.list(type: .or))
        return HelpTopic(String(localized: "Model packs", bundle: .module), Text("A model pack reads what macOS reads poorly or not at all, such as Chinese and Japanese text, math formulas, or tables and charts. It’s downloaded once, from \(hosts), and stays on this Mac; nothing you capture leaves it.", bundle: .module))
    }
}

/// One pack in the list: its name, what it does, where it stands, and what can be done with it now.
private struct ModelPackRow: View {
    let pack: ModelPack
    let state: ModelPackCenter.State
    let needsRepair: Bool
    @Binding var isEnabled: Bool
    let download: () -> Void
    let pause: () -> Void
    let cancel: () -> Void
    let readLicense: () -> Void
    let remove: () -> Void

    /// What the pack reads, told apart at a glance: text, formulas, or tables and charts.
    private var symbol: String {
        switch pack.id {
        case ModelPackCatalog.ppocrV6Small.id: "character.textbox"
        case ModelPackCatalog.ppFormulaNetPlusL.id: "function"
        case ModelPackCatalog.paddleOCRVL.id: "tablecells"
        default: "text.viewfinder"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                // A name a few points too long for the well is set a little smaller, not cut ("Chinese and Japanese T…").
                Text(pack.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help(pack.name)
                if !pack.summary.isEmpty {
                    Text(pack.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(pack.summary)
                }
                if case .downloading(let done) = state {
                    ProgressView(value: Double(min(done, pack.size)), total: Double(pack.size))
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .accessibilityLabel(Text("Downloading \(pack.name)", bundle: .module))
                    Text("\(Self.size(done)) of \(Self.size(pack.size))", bundle: .module)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if case .preparing = state {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Preparing…", bundle: .module)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(subtitle)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let reason {
                        Text(verbatim: reason)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(Text(verbatim: reason))
                    }
                }
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var actions: some View {
        switch state {
        case .available:
            Button(action: download) { Text("Download…", bundle: .module) }
                .controlSize(.small)
        case .updateAvailable:
            Button(action: download) { Text("Update", bundle: .module) }
                .controlSize(.small)
            SettingsMoreMenu {
                Button(action: cancel) { Text("Cancel Update", bundle: .module) }
                // The earlier version may still be installed, and read until the update is (`ModelPack.readsEarlier`).
                Divider()
                Button(role: .destructive, action: remove) { Text("Remove…", bundle: .module) }
            }
        case .downloading:
            Button(action: pause) { Text("Pause", bundle: .module) }
                .controlSize(.small)
            SettingsMoreMenu {
                Button(action: cancel) { Text("Cancel Download", bundle: .module) }
            }
        case .preparing:
            SettingsMoreMenu {
                Button(role: .destructive, action: remove) { Text("Remove…", bundle: .module) }
            }
        case .paused, .failed:
            Button(action: download) {
                if needsRepair { Text(verbatim: String(localized: "Repair", bundle: .module)) } else { Text("Resume", bundle: .module) }
            }
                .controlSize(.small)
            SettingsMoreMenu {
                if needsRepair {
                    Button(role: .destructive, action: remove) { Text("Remove…", bundle: .module) }
                } else {
                    Button(action: cancel) { Text("Cancel Download", bundle: .module) }
                }
            }
        case .installed:
            Toggle(isOn: $isEnabled) {
                Text("Enable \(pack.name)", bundle: .module)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .help(isEnabled ? Text("Enabled", bundle: .module) : Text("Disabled", bundle: .module))
            SettingsMoreMenu {
                Button(action: readLicense) { Text("License…", bundle: .module) }
                Divider()
                Button(role: .destructive, action: remove) { Text("Remove…", bundle: .module) }
            }
        }
    }

    private var subtitle: String {
        switch state {
        case .available:
            String(localized: "\(Self.size(pack.size)) · \(pack.license.name)", bundle: .module)
        case .updateAvailable(_, let carried):
            if carried > 0 {
                String(localized: "Update available · \(Self.size(carried)) of \(Self.size(pack.size)) ready", bundle: .module)
            } else {
                String(localized: "Update available · \(Self.size(pack.size))", bundle: .module)
            }
        case .paused(let done):
            String(localized: "Paused · \(Self.size(done)) of \(Self.size(pack.size))", bundle: .module)
        case .failed(_, let done):
            needsRepair ? String(localized: "Needs repair", bundle: .module) : String(localized: "Couldn’t download · \(Self.size(done)) of \(Self.size(pack.size))", bundle: .module)
        case .installed:
            isEnabled
                ? String(localized: "Installed · \(Self.size(pack.size)) · \(pack.license.name)", bundle: .module)
                : String(localized: "Disabled · \(Self.size(pack.size)) · \(pack.license.name)", bundle: .module)
        case .downloading, .preparing:
            ""
        }
    }

    /// Why the last download failed, for the tooltip and VoiceOver.
    private var reason: String? {
        if case .failed(let message, _) = state { message } else { nil }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Settings › Text › Download mirror: optional HTTPS mirror tried before Hugging Face (e.g. `hf-mirror.com`).
struct ModelPackMirrorRow: View {
    @Bindable var settings: SettingsStore
    @State private var customMode = false
    @State private var customText = ""
    /// Whether the address as typed has been offered (Return, or leaving the field): only then is it judged.
    @State private var customOffered = false
    @FocusState private var customFocused: Bool

    static let hfMirrorURL = "https://hf-mirror.com"

    static var help: HelpTopic {
        HelpTopic(
            String(localized: "Download mirror", bundle: .module),
            Text("Optional HTTPS mirror tried before Hugging Face when downloading model packs (such as https://hf-mirror.com). Every downloaded file is still verified by SHA-256.", bundle: .module)
        )
    }

    enum Preset: String, CaseIterable, Identifiable {
        case defaultHost
        case hfMirror
        case custom

        var id: String { rawValue }

        static func matching(_ raw: String) -> Preset {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return .defaultHost }
            if ModelPack.normalizedMirrorOrigin(trimmed)?.absoluteString == hfMirrorURL { return .hfMirror }
            return .custom
        }
    }

    private var selectedPreset: Preset {
        if customMode { return .custom }
        return Preset.matching(settings.modelPackMirrorURL)
    }

    private var customInvalid: Bool {
        let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && ModelPack.normalizedMirrorOrigin(trimmed) == nil
    }

    var body: some View {
        SettingsRow(String(localized: "Download mirror", bundle: .module)) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(selection: Binding(get: { selectedPreset }, set: choose)) {
                    Text("Default (Hugging Face)", bundle: .module).tag(Preset.defaultHost)
                    Text(verbatim: "hf-mirror.com").tag(Preset.hfMirror)
                    Divider()
                    Text("Custom…", bundle: .module).tag(Preset.custom)
                } label: {
                    Text("Download mirror", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()

                if selectedPreset == .custom {
                    TextField(text: $customText, prompt: Text(verbatim: "https://mirror.example.com")) {
                        Text("Custom mirror URL", bundle: .module)
                    }
                    .labelsHidden()
                    .frame(width: 250)
                    .focused($customFocused)
                    // Kept on Return or on leaving the field, never while typing: half an address is no mirror.
                    .onSubmit(commitCustom)
                    .onChange(of: customFocused) { _, focused in
                        if !focused { commitCustom() }
                    }
                    .onChange(of: customText) { _, _ in customOffered = false }
                    if customInvalid, customOffered {
                        SettingsWarning(Text("Enter a valid https:// mirror address, such as https://hf-mirror.com.", bundle: .module))
                            .frame(maxWidth: 340, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onAppear {
            if Preset.matching(settings.modelPackMirrorURL) == .custom {
                customMode = true
                customText = settings.modelPackMirrorURL
            } else {
                customMode = false
                customText = ""
            }
        }
        .onChange(of: settings.modelPackMirrorURL) { _, newValue in
            let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
            if newValue.isEmpty, !trimmed.isEmpty, ModelPack.normalizedMirrorOrigin(trimmed) != nil {
                customMode = false
                customText = ""
            } else if Preset.matching(newValue) == .custom {
                customMode = true
                if ModelPack.normalizedMirrorOrigin(trimmed)?.absoluteString != newValue {
                    customText = newValue
                }
            }
        }
    }

    private func choose(_ preset: Preset) {
        switch preset {
        case .defaultHost:
            customMode = false
            customText = ""
            settings.modelPackMirrorURL = ""
        case .hfMirror:
            customMode = false
            customText = ""
            settings.modelPackMirrorURL = Self.hfMirrorURL
        case .custom:
            customMode = true
            customText = settings.modelPackMirrorURL
        }
    }

    private func commitCustom() {
        let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            // No address is the default host, which the pop-up then says.
            settings.modelPackMirrorURL = ""
            customMode = false
        } else if let normalized = ModelPack.normalizedMirrorOrigin(trimmed) {
            settings.modelPackMirrorURL = normalized.absoluteString
        }
        customOffered = true
    }
}

/// What a pack's first download asks: what it is, where it comes from, how large it is, and its license to read.
private struct ModelPackConsent: View {
    let pack: ModelPack
    let center: ModelPackCenter
    let settings: SettingsStore
    let done: () -> Void
    @State private var license: Result<String, Error>?
    @State private var isFallbackLicense = false
    @State private var attempt = 0

    private var configuredMirror: String? {
        settings.modelPackMirrorURL.isEmpty ? nil : settings.modelPackMirrorURL
    }

    private var sourceDescription: String {
        if let mirrorHost = ModelPack.normalizedMirrorOrigin(configuredMirror)?.host(),
           mirrorHost.lowercased() != "huggingface.co" {
            return "\(mirrorHost) (\(pack.host))"
        }
        return pack.host
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download “\(pack.name)”?", bundle: .module)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(pack.summary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Size", bundle: .module).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(verbatim: ModelPackRow.size(pack.size))
                }
                GridRow {
                    Text("From", bundle: .module).foregroundStyle(.secondary)
                    Text(verbatim: sourceDescription)
                }
                GridRow {
                    Text("License", bundle: .module).foregroundStyle(.secondary)
                    Link(pack.license.name, destination: pack.license.url)
                }
                GridRow {
                    Text("Original model", bundle: .module).foregroundStyle(.secondary)
                    Link(pack.original.host().map { "\($0)\(pack.original.path())" } ?? pack.original.absoluteString, destination: pack.original)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.callout)
            Text("Checked before it’s used and kept on this Mac; nothing you capture is sent. Remove it any time in Settings › Text.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LicenseWell(license: license) { attempt += 1 }
            if isFallbackLicense {
                HStack(spacing: 8) {
                    Text("Showing offline license preview. The pack’s own license is still verified during download.", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { attempt += 1 } label: { Text("Try Again", bundle: .module) }
                        .controlSize(.small)
                }
            }
            HStack {
                Spacer()
                Button(role: .cancel, action: done) {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    center.download(pack, customMirror: configuredMirror)
                    done()
                } label: {
                    Text("Download", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasLicense)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task(id: attempt) { await load() }
    }

    private var hasLicense: Bool {
        if case .success = license { true } else { false }
    }

    private func load() async {
        license = nil
        isFallbackLicense = false
        do {
            let loaded = try await center.licenseOrFallback(of: pack, customMirror: configuredMirror)
            try Task.checkCancellation()
            license = .success(loaded.text)
            isFallbackLicense = loaded.isFallback
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { license = .failure(error) }
        }
    }
}

/// An installed pack's license, to read again.
private struct ModelPackLicense: View {
    let pack: ModelPack
    let center: ModelPackCenter
    let done: () -> Void
    @State private var license: Result<String, Error>?

    private struct Missing: LocalizedError {
        var errorDescription: String? { String(localized: "The license isn’t on this Mac.", bundle: .module) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("“\(pack.name)” License", bundle: .module)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LicenseWell(license: license, height: 260, retry: nil)
            HStack {
                Spacer()
                Button(action: done) { Text("Done", bundle: .module) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .background {
            Button(action: done) { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .padding(20)
        .frame(width: 440)
        .task {
            if let text = await center.installedLicense(of: pack) { license = .success(text) } else { license = .failure(Missing()) }
        }
    }
}

/// A license's text in the rounded well, its hard-wrapped lines joined so they flow at the well's width.
struct LicenseWell: View {
    let license: Result<String, Error>?
    var height: CGFloat = 180
    let retry: (() -> Void)?

    var body: some View {
        Group {
            switch license {
            case nil:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .success(let text):
                ScrollView {
                    Text(verbatim: Self.reflowed(text))
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .accessibilityLabel(Text("License", bundle: .module))
            case .failure(let error):
                VStack(spacing: 8) {
                    Text(verbatim: error.localizedDescription)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let retry {
                        Button(action: retry) { Text("Try Again", bundle: .module) }
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: height)
        .settingsWell()
    }

    /// Paragraphs as blank lines divide them, each one line: licenses such as Apache-2.0 come wrapped at about 78
    /// characters, which a narrower well would break again mid-line. A web address keeps a line of its own, as a
    /// notice of what was changed lists them one under another.
    static func reflowed(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { paragraph in
                var lines: [String] = []
                var joining = false
                for line in paragraph.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
                    let address = line.hasPrefix("https://") || line.hasPrefix("http://")
                    if joining, !address, let last = lines.popLast() {
                        lines.append(last + " " + line)
                    } else {
                        lines.append(line)
                    }
                    joining = !address
                }
                return lines.joined(separator: "\n")
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

#if DEBUG
public extension Notification.Name {
    /// Opens the first-download sheet for the pack whose id is `userInfo["id"]`, in a Text pane on screen.
    static let debugOpenModelPackConsent = Notification.Name("OhMyShotDebugOpenModelPackConsent")
    /// Opens the installed pack's license sheet, as License… in its menu does.
    static let debugOpenModelPackLicense = Notification.Name("OhMyShotDebugOpenModelPackLicense")
    /// Asks to turn cloud reading off, as choosing Off with a key saved does, so its confirmation shows.
    static let debugOpenCloudSwitch = Notification.Name("OhMyShotDebugOpenCloudSwitch")
}
#endif
