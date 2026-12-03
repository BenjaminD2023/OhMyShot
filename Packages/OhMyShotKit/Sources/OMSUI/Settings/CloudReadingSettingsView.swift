import AppKit
import OMSCore
import SwiftUI

/// Settings › Text › Cloud reading: the service whose model reads pictures this Mac reads poorly, set up in place
/// (model, address, key), where it reads by itself, and a Test. Switching services or turning Off preserves each
/// service's Keychain key; Clear removes the active service's saved key explicitly.
struct CloudReadingRow: View {
    let store: CloudModelStore
    /// Its group's help, when it heads the group (without model packs to show before it).
    var help: [HelpTopic] = []
    @State private var draft: CloudModel?
    @State private var key = ""
    @State private var test = SettingsTestState.idle
    @State private var testTask: Task<Void, Never>?
    @State private var testSequence: UInt64 = 0
    @State private var confirmingClearKey = false

    /// Its part of its group's help: what cloud reading is, and, with a model set up, what its switches and Test do.
    static func help(store: CloudModelStore) -> [HelpTopic] {
        var topics = [HelpTopic(String(localized: "Cloud reading", bundle: .module), Text("Reads pictures with a model you have an account with, such as Claude, GPT, or Qwen, or one on this Mac with Ollama, where this Mac reads them poorly: handwriting, dense tables, complex layouts. The picture goes from this Mac straight to the service, which may charge for it: when you press Read with in the Recognized Text window, and by itself where you turn that on below. Keys stay in the Keychain.", bundle: .module))]
        guard store.model != nil else { return topics }
        topics += [
            HelpTopic(String(localized: "Every picture in the Recognized Text window", bundle: .module), Text("Without it, the window’s Read with button sends a picture when you press it.", bundle: .module)),
            HelpTopic(String(localized: "Capture Text", bundle: .module), Text("Capture Text waits for the model’s reading before it copies, and copies this Mac’s reading when the model can’t read it.", bundle: .module)),
            HelpTopic(String(localized: "Test", bundle: .module), Text("Sends a small picture of the words “\(CloudReader.testText)” to the service and checks that the model reads them back. The service may charge for it, as for any request.", bundle: .module)),
        ]
        return topics
    }

    /// The fields' width, so they end at one edge.
    private static let fieldWidth: CGFloat = 250

    var body: some View {
        SettingsRow(String(localized: "Cloud reading", bundle: .module), help: help) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(selection: Binding(get: { store.model?.preset ?? (store.model == nil ? nil : .other) }, set: choose)) {
                    Text("Off", bundle: .module).tag(CloudModel.Preset?.none)
                    Divider()
                    ForEach(CloudModel.Preset.allCases) { preset in
                        Text(verbatim: preset.title).tag(CloudModel.Preset?.some(preset))
                    }
                } label: {
                    Text("Cloud reading", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
                if let model = draft {
                    fields(model)
                }
            }
        }
        .onAppear { draft = store.model }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .debugOpenCloudSwitch)) { _ in
            if store.hasKey { confirmingClearKey = true }
        }
        #endif
        .onChange(of: store.model) {
            guard draft != store.model else { return }
            draft = store.model
            key = ""
            cancelTest()
        }
        .confirmationDialog(
            Text("Remove saved API key?", bundle: .module),
            isPresented: $confirmingClearKey,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                store.clearKey()
                key = ""
                cancelTest()
            } label: {
                Text("Remove Key", bundle: .module)
            }
        } message: {
            Text("The API key saved for \(store.model?.displayName ?? "") will be deleted from the Keychain.", bundle: .module)
        }
        .onDisappear {
            cancelTest()
            key = ""
        }
    }

    /// Switches services or turns cloud reading Off while keeping each service's Keychain key intact.
    private func choose(_ preset: CloudModel.Preset?) {
        guard preset != store.model?.preset || (preset == nil) != (store.model == nil) else { return }
        cancelTest()
        key = ""
        store.choose(preset)
        draft = store.model
    }

    @ViewBuilder private func fields(_ model: CloudModel) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
            if model.preset == .other || model.preset == nil {
                field(Text("Name", bundle: .module)) {
                    TextField(text: binding(\.name), prompt: Text(verbatim: model.host ?? "")) { Text("Name", bundle: .module) }
                        .labelsHidden()
                        .help(Text("What the Read with button calls it.", bundle: .module))
                }
            }
            field(Text("Model", bundle: .module)) {
                TextField(text: binding(\.model), prompt: Text("Required", bundle: .module)) { Text("Model", bundle: .module) }
                    .labelsHidden()
                    .help(Text("The name of a model that reads pictures, as the service lists it.", bundle: .module))
            }
            field(Text("Base URL", bundle: .module)) {
                TextField(text: binding(\.address), prompt: Text(verbatim: model.kind == .anthropic ? "https://api.anthropic.com" : "https://api.example.com/v1")) { Text("Base URL", bundle: .module) }
                    .labelsHidden()
                    .help(Text("The service’s address with its version, as its documentation gives it. Plain http:// works only on this Mac or your local network.", bundle: .module))
            }
            field(Text("API key", bundle: .module)) {
                HStack(spacing: 6) {
                    SecureField(
                        text: Binding(get: { key }, set: {
                            guard $0 != key else { return }
                            cancelTest()
                            key = $0
                        }),
                        prompt: store.hasKey ? Text("Saved in Keychain", bundle: .module) : model.needsKey ? Text("Required", bundle: .module) : Text("Optional", bundle: .module)
                    ) { Text("API key", bundle: .module) }
                        .labelsHidden()
                        .help(Text(verbatim: String(localized: "Test the connection to save this key for this address.", bundle: .module)))
                        .onSubmit(runTest)
                    if store.hasKey {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.secondary)
                            .help(Text("Saved in the Keychain. Type a new key to replace it.", bundle: .module))
                            .accessibilityHidden(true)
                        Button {
                            confirmingClearKey = true
                        } label: {
                            Text("Clear", bundle: .module)
                        }
                        .controlSize(.small)
                        .help(Text("Remove saved API key from the Keychain", bundle: .module))
                    }
                }
            }
        }
        .frame(width: Self.fieldWidth + 70, alignment: .leading)

        VStack(alignment: .leading, spacing: 4) {
            Text("Read by itself in", bundle: .module)
                .foregroundStyle(.secondary)
            Toggle(isOn: Binding(get: { store.readsInPanel }, set: { cancelTest(); store.readsInPanel = $0 })) {
                Text("Every picture in the Recognized Text window", bundle: .module)
            }
            Toggle(isOn: Binding(get: { store.readsCaptureText }, set: { cancelTest(); store.readsCaptureText = $0 })) {
                Text("Capture Text", bundle: .module)
            }
        }

        if let issue = model.issue(hasKey: store.hasKey || keyTyped) {
            SettingsWarning(Text(issue))
                .frame(maxWidth: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        } else if keyTyped {
            // A key is kept only once it has read the test picture at this address, which nothing else here says.
            SettingsWarning(Text("This key isn’t saved yet. Press Test to check it and save it.", bundle: .module))
                .frame(maxWidth: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }

        SettingsTestRow(state: test, title: Text("Test", bundle: .module), cancel: cancelTest, run: runTest)
    }

    private func field<Content: View>(_ label: Text, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            label
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            content()
                .frame(width: Self.fieldWidth)
        }
    }

    private func binding(_ path: WritableKeyPath<CloudModel, String>) -> Binding<String> {
        Binding(get: { draft?[keyPath: path] ?? "" }, set: { value in
            guard var edited = draft, edited[keyPath: path] != value else { return }
            edited[keyPath: path] = value
            cancelTest()
            if edited.origin != draft?.origin { key = "" }
            draft = edited
            store.update(edited)
        })
    }

    /// Whether a key is typed in the field, not yet saved: spaces alone are none.
    private var keyTyped: Bool {
        !key.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func cancelTest() {
        testSequence += 1
        testTask?.cancel()
        testTask = nil
        test = .idle
    }

    private func runTest() {
        cancelTest()
        guard let model = draft, model == store.model else { return }
        let sequence = testSequence
        if let issue = model.issue(hasKey: store.hasKey || keyTyped) {
            test = .failed(issue)
            return
        }
        guard let picture = CloudReader.testPicture() else { return }
        test = .running
        let snapshot = store.secrets(typing: key, for: model)
        let verifiedKey = CloudModelStore.keyField(for: model).flatMap { snapshot.secret($0, of: model.id) }
        let reader = CloudReader(secrets: snapshot, sessionConfiguration: CloudReader.testConfiguration)
        testTask = Task {
            defer { if sequence == testSequence { testTask = nil } }
            let started = ContinuousClock.now
            do {
                let reading = try await reader.read(picture, with: model)
                guard sequence == testSequence, !Task.isCancelled, model == store.model else { return }
                try finishTest(reading, started: started, verifiedKey: verifiedKey)
            } catch {
                finishTest(error, for: model, sequence: sequence)
            }
        }
    }

    private func finishTest(_ error: any Error, for model: CloudModel, sequence: UInt64) {
        guard sequence == testSequence else { return }
        if error is CancellationError { test = .idle }
        else if model == store.model { test = .failed(error.localizedDescription) }
    }

    private func finishTest(_ reading: CloudReading, started: ContinuousClock.Instant, verifiedKey: String?) throws {
        let seconds = (ContinuousClock.now - started).components
        let elapsed = (Double(seconds.seconds) + Double(seconds.attoseconds) / 1e18).formatted(.number.precision(.fractionLength(1)))
        guard reading.isComplete && CloudReader.answersTest(reading.text) else {
            let answer = reading.text.isEmpty ? "—" : String(reading.text.prefix(120))
            test = .failed(String(localized: "The model answered, but not with the words in the picture: “\(answer)”. Check that it reads pictures.", bundle: .module))
            return
        }
        if let verifiedKey { try store.setKey(verifiedKey) }
        key = ""
        test = .succeeded(String(localized: "\(reading.model) read the test picture in \(elapsed) s.", bundle: .module))
    }
}
