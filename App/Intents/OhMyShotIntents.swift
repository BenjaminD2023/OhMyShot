import AppIntents
import Foundation
import OMSCore
import UniformTypeIdentifiers

// The app's actions in Shortcuts and Spotlight. They run what the menu, the keyboard shortcuts, and the URL API run,
// and need no caller's approval: the user made the shortcut. A capture hands its picture on to the next action, and
// Capture Text its text, which the URL API cannot.

/// Hands the actions what they run, once the app has started: a shortcut can launch the app, and its action then
/// waits for the start, which can itself wait for a quitting copy of the app.
enum ShortcutsBridge {
    private static var actions: ShortcutActions?
    private static var waiting: [CheckedContinuation<ShortcutActions, Never>] = []

    static func started(_ actions: ShortcutActions) {
        self.actions = actions
        for continuation in waiting { continuation.resume(returning: actions) }
        waiting = []
    }

    static func current() async -> ShortcutActions {
        if let actions { return actions }
        return await withCheckedContinuation { waiting.append($0) }
    }
}

// MARK: - Choices

/// What happens to a capture after it is taken, beside what Settings says: the URL API's `action`.
nonisolated enum AfterCaptureOption: String, AppEnum {
    case copy
    case save
    case annotate
    case upload
    case pin

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "After Capture"
    static let caseDisplayRepresentations: [AfterCaptureOption: DisplayRepresentation] = [
        .copy: DisplayRepresentation(title: "Copy", image: .init(systemName: "doc.on.doc")),
        .save: DisplayRepresentation(title: "Save", image: .init(systemName: "square.and.arrow.down")),
        .annotate: DisplayRepresentation(title: "Annotate", image: .init(systemName: "pencil.and.scribble")),
        .upload: DisplayRepresentation(title: "Upload", image: .init(systemName: "icloud.and.arrow.up")),
        .pin: DisplayRepresentation(title: "Pin", image: .init(systemName: "pin")),
    ]

    var action: CaptureAction {
        switch self {
        case .copy: .copy
        case .save: .save
        case .annotate: .annotate
        case .upload: .upload
        case .pin: .pin
        }
    }
}

nonisolated enum DesktopIconsOption: String, AppEnum {
    case hide
    case show
    case toggle

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Desktop Icons"
    static let caseDisplayRepresentations: [DesktopIconsOption: DisplayRepresentation] = [
        .hide: "Hide",
        .show: "Show",
        .toggle: "Toggle",
    ]
}

nonisolated struct CustomCaptureShortcutEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Custom Capture Shortcut"
    static let defaultQuery = CustomCaptureShortcutQuery()

    let id: UUID
    let name: String
    let mode: CustomCaptureShortcut.Mode

    init(_ preset: CustomCaptureShortcut) {
        id = preset.id
        name = preset.displayTitle
        mode = preset.mode
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(mode.title)", image: .init(systemName: mode.symbolName))
    }
}

nonisolated struct CustomCaptureShortcutQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [CustomCaptureShortcutEntity] {
        let store = CustomCaptureShortcutStore()
        return identifiers.compactMap { store.shortcut(id: $0).map(CustomCaptureShortcutEntity.init) }
    }

    @MainActor
    func suggestedEntities() async throws -> [CustomCaptureShortcutEntity] {
        CustomCaptureShortcutStore().shortcuts.map(CustomCaptureShortcutEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [CustomCaptureShortcutEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return CustomCaptureShortcutStore().shortcuts
            .filter { query.isEmpty || $0.displayTitle.localizedStandardContains(query) }
            .map(CustomCaptureShortcutEntity.init)
    }
}

/// What an action tells Shortcuts when it cannot run.
nonisolated enum ShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
    case needsScreenRecording
    case noUploadDestination
    case unreadableImage
    case needsFormulaPack
    case unsupportedMacOS
    case missingCustomShortcut

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .needsScreenRecording: "OhMyShot needs Screen Recording permission. Turn it on in System Settings › Privacy & Security, then try again."
        case .noUploadDestination: "No upload destination is set up. Add one in OhMyShot’s Settings › Sharing."
        case .unreadableImage: "The image couldn’t be read."
        case .needsFormulaPack: "Reading formulas needs the Math Formulas model pack. Download it in OhMyShot’s Settings › Text › Model packs."
        case .unsupportedMacOS: "Replay requires macOS 27 or later."
        case .missingCustomShortcut: "This custom capture shortcut no longer exists. Choose another one in Shortcuts."
        }
    }
}

// MARK: - Capturing

/// Runs a capture command and hands its picture on; nothing when it was cancelled.
@MainActor
private func capture(_ command: AutomationCommand) async throws -> some IntentResult & ReturnsValue<IntentFile?> {
    guard let file = try await ShortcutsBridge.current().capture(command) else { return .result(value: nil) }
    return .result(value: IntentFile(data: file.data, filename: file.name, type: file.type))
}

struct AllInOneCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "All-In-One"
    static let description = IntentDescription("Open All-In-One to choose what to capture and what to do with it.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.allInOne(AutomationRegion()))
        return .result()
    }
}

struct RunCustomCaptureShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Custom Capture Shortcut"
    static let description = IntentDescription("Run a capture preset saved in OhMyShot’s Settings › Shortcuts.")

    @Parameter(title: "Custom Capture Shortcut")
    var shortcut: CustomCaptureShortcutEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$shortcut)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let actions = await ShortcutsBridge.current()
        try Task.checkCancellation()
        try actions.runCustomCaptureShortcut(id: shortcut.id)
        return .result()
    }
}

struct CaptureAreaIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Area"
    static let description = IntentDescription("Choose an area of the screen and capture it. The screenshot is passed to the next action.")

    @Parameter(title: "After Capture", description: "An extra action for the screenshot, on top of what Settings does after a capture.")
    var after: AfterCaptureOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Capture an area, then \(\.$after)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        try await capture(.captureArea(AutomationRegion(), action: after?.action))
    }
}

struct CaptureWindowIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Window"
    static let description = IntentDescription("Click a window to capture it with its shadow. The screenshot is passed to the next action.")

    @Parameter(title: "After Capture", description: "An extra action for the screenshot, on top of what Settings does after a capture.")
    var after: AfterCaptureOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Capture a window, then \(\.$after)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        try await capture(.captureWindow(action: after?.action))
    }
}

struct CaptureFullscreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Fullscreen"
    static let description = IntentDescription("Capture the whole display under the pointer. The screenshot is passed to the next action.")

    @Parameter(title: "After Capture", description: "An extra action for the screenshot, on top of what Settings does after a capture.")
    var after: AfterCaptureOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Capture the screen, then \(\.$after)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        try await capture(.captureFullscreen(action: after?.action))
    }
}

struct CapturePreviousAreaIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Previous Area"
    static let description = IntentDescription("Capture the area chosen last again, as it is on screen now. The screenshot is passed to the next action.")

    @Parameter(title: "After Capture", description: "An extra action for the screenshot, on top of what Settings does after a capture.")
    var after: AfterCaptureOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Capture the previous area, then \(\.$after)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        try await capture(.capturePreviousArea(action: after?.action))
    }
}

struct SelfTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Self-Timer"
    static let description = IntentDescription("Choose an area or a window; it is captured once the Self-Timer delay is over. The screenshot is passed to the next action.")

    @Parameter(title: "After Capture", description: "An extra action for the screenshot, on top of what Settings does after a capture.")
    var after: AfterCaptureOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Capture with the Self-Timer, then \(\.$after)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        try await capture(.selfTimer(action: after?.action))
    }
}

// MARK: - Text

struct CaptureTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Text"
    static let description = IntentDescription("Drag over text on screen to copy it. The text is passed to the next action.")

    @Parameter(title: "Keep Line Breaks", default: true)
    var keepsLineBreaks: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Capture text on screen") {
            \.$keepsLineBreaks
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let actions = await ShortcutsBridge.current()
        return .result(value: try await actions.captureText(keepsLineBreaks: keepsLineBreaks))
    }
}

struct RecognizeTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Recognize Text in Image"
    static let description = IntentDescription("Read the text in an image on this Mac, as Capture Text reads the screen. Nothing is copied.")

    @Parameter(title: "Image", supportedContentTypes: [.image])
    var image: IntentFile

    @Parameter(title: "Keep Line Breaks", default: true)
    var keepsLineBreaks: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Recognize text in \(\.$image)") {
            \.$keepsLineBreaks
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let actions = await ShortcutsBridge.current()
        return .result(value: try await actions.text(inImage: image.data, keepsLineBreaks: keepsLineBreaks))
    }
}

// MARK: - Formulas

struct CaptureFormulaIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Formula"
    static let description = IntentDescription("Read a formula on screen. The next action receives raw LaTeX; the clipboard uses the formula delimiters in Settings. Needs the Math Formulas model pack.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let actions = await ShortcutsBridge.current()
        return .result(value: try await actions.captureFormula())
    }
}

struct RecognizeFormulaIntent: AppIntent {
    static let title: LocalizedStringResource = "Recognize Formula in Image"
    static let description = IntentDescription("Read a formula in an image on this Mac and return raw LaTeX. Nothing is copied. Needs the Math Formulas model pack.")

    @Parameter(title: "Image", supportedContentTypes: [.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Recognize the formula in \(\.$image)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let actions = await ShortcutsBridge.current()
        return .result(value: try await actions.formula(inImage: image.data))
    }
}

// MARK: - Pictures

struct PinImageIntent: AppIntent {
    static let title: LocalizedStringResource = "Pin Image"
    static let description = IntentDescription("Keep an image on screen above every window.")

    @Parameter(title: "Image", supportedContentTypes: [.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Pin \(\.$image)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let actions = await ShortcutsBridge.current()
        try actions.pin(image.data)
        return .result()
    }
}

struct AnnotateImageIntent: AppIntent {
    static let title: LocalizedStringResource = "Annotate Image"
    static let description = IntentDescription("Open an image in the annotation editor. It is added to Capture History.")

    @Parameter(title: "Image", supportedContentTypes: [.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Annotate \(\.$image)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let actions = await ShortcutsBridge.current()
        let name = image.filename.isEmpty ? "Shortcut" : (image.filename as NSString).deletingPathExtension
        try await actions.annotate(image.data, name: name)
        return .result()
    }
}

struct UploadImageIntent: AppIntent {
    static let title: LocalizedStringResource = "Upload Image"
    static let description = IntentDescription("Upload an image to your default upload destination and return its link.")

    @Parameter(title: "Image", supportedContentTypes: [.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Upload \(\.$image)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<URL> {
        let actions = await ShortcutsBridge.current()
        let link = try await actions.upload(image.data, filename: image.filename, type: image.type)
        return .result(value: link)
    }
}

// MARK: - Modes

struct AnnotateAreaIntent: AppIntent {
    static let title: LocalizedStringResource = "Annotate Area"
    static let description = IntentDescription("Choose an area of the screen and annotate it right in place.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.annotateArea(AutomationRegion()))
        return .result()
    }
}

struct TranslateAreaIntent: AppIntent {
    static let title: LocalizedStringResource = "Translate Area"
    static let description = IntentDescription("Drag over text on screen to translate it on this Mac.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.translateArea(AutomationRegion()))
        return .result()
    }
}

struct PickColorIntent: AppIntent {
    static let title: LocalizedStringResource = "Pick Color"
    static let description = IntentDescription("Pick a color from the screen and copy it to the clipboard.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.pickColor)
        return .result()
    }
}

struct MeasureScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Measure Screen"
    static let description = IntentDescription("Measure distances and element sizes on screen.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.measure)
        return .result()
    }
}

struct DrawOnScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Draw on Screen"
    static let description = IntentDescription("Draw over the screen, or stop drawing while active.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.drawOnScreen)
        return .result()
    }
}

struct ScreenGuidesIntent: AppIntent {
    static let title: LocalizedStringResource = "Guides & Layout"
    static let description = IntentDescription("Show or hide alignment guides and layout grids over the screen.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.screenGuides)
        return .result()
    }
}

struct SaveReplayIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Replay"
    static let description = IntentDescription("Save the last 15 seconds buffered by Replay.")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard #available(macOS 27, *) else {
            throw ShortcutFailure.unsupportedMacOS
        }
        try await run(.saveReplay)
        return .result()
    }
}

struct RecordScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Record Screen"
    static let description = IntentDescription("Choose an area, a window, or the whole screen to record. While recording, stops it.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.recordScreen(AutomationRegion()))
        return .result()
    }
}

struct ScrollingCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Scrolling Capture"
    static let description = IntentDescription("Choose the part of the screen that scrolls and capture all of it. While capturing, finishes it.")

    @Parameter(title: "Auto-scroll", default: false)
    var autoScrolls: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Start a scrolling capture") {
            \.$autoScrolls
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.scrollingCapture(AutomationRegion(), start: false, autoscroll: autoScrolls))
        return .result()
    }
}

struct OpenHistoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Capture History"
    static let description = IntentDescription("Open the window with every capture kept.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await run(.openHistory)
        return .result()
    }
}

struct DesktopIconsIntent: AppIntent {
    static let title: LocalizedStringResource = "Hide or Show Desktop Icons"
    static let description = IntentDescription("Cover the desktop icons with the wallpaper, or show them again. Windows stay above.")

    @Parameter(title: "Desktop Icons", default: .toggle)
    var operation: DesktopIconsOption

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$operation) desktop icons")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        switch operation {
        case .hide: try await run(.hideDesktopIcons)
        case .show: try await run(.showDesktopIcons)
        case .toggle: try await run(.toggleDesktopIcons)
        }
        return .result()
    }
}

@MainActor
private func run(_ command: AutomationCommand) async throws {
    let actions = await ShortcutsBridge.current()
    try Task.checkCancellation()
    try actions.perform(command)
}

// MARK: - Spotlight and Siri

nonisolated struct OhMyShotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunCustomCaptureShortcutIntent(),
            phrases: ["Run a capture preset with \(.applicationName)"],
            shortTitle: "Run Custom Capture Shortcut",
            systemImageName: "rectangle.stack"
        )
        AppShortcut(
            intent: AllInOneCaptureIntent(),
            phrases: ["Open All-In-One with \(.applicationName)"],
            shortTitle: "All-In-One",
            systemImageName: "camera.viewfinder"
        )
        AppShortcut(
            intent: CaptureAreaIntent(),
            phrases: ["Capture an area with \(.applicationName)", "Take a screenshot with \(.applicationName)"],
            shortTitle: "Capture Area",
            systemImageName: "rectangle.dashed"
        )
        AppShortcut(
            intent: CaptureWindowIntent(),
            phrases: ["Capture a window with \(.applicationName)"],
            shortTitle: "Capture Window",
            systemImageName: "macwindow"
        )
        AppShortcut(
            intent: CaptureFullscreenIntent(),
            phrases: ["Capture the screen with \(.applicationName)"],
            shortTitle: "Capture Fullscreen",
            systemImageName: "display"
        )
        AppShortcut(
            intent: CaptureTextIntent(),
            phrases: ["Capture text with \(.applicationName)", "Copy text on screen with \(.applicationName)"],
            shortTitle: "Capture Text",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: RecordScreenIntent(),
            phrases: ["Record the screen with \(.applicationName)"],
            shortTitle: "Record Screen",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: ScrollingCaptureIntent(),
            phrases: ["Start a scrolling capture with \(.applicationName)"],
            shortTitle: "Scrolling Capture",
            systemImageName: "arrow.up.and.down.text.horizontal"
        )
        AppShortcut(
            intent: OpenHistoryIntent(),
            phrases: ["Open \(.applicationName) capture history"],
            shortTitle: "Capture History",
            systemImageName: "clock.arrow.circlepath"
        )
        AppShortcut(
            intent: DesktopIconsIntent(),
            phrases: ["Hide desktop icons with \(.applicationName)", "Toggle desktop icons with \(.applicationName)"],
            shortTitle: "Desktop Icons",
            systemImageName: "eye.slash"
        )
    }
}
