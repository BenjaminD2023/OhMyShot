import AppKit
import Carbon.HIToolbox
import Foundation
import KeyboardShortcuts
import SwiftUI

/// Native `NSSearchField`-based shortcut recorder matching `KeyboardShortcuts.RecorderCocoa` visually while
/// supporting both standard key combinations (e.g. ⇧⌘4) and double-tapped modifier keys (⌘⌘, ⌥⌥, ⌃⌃, ⇧⇧).
final class ShortcutRecorderField: NSSearchField, NSSearchFieldDelegate {
    private static weak var activeRecorder: ShortcutRecorderField?
    private static var previousKeyboardShortcutsEnabled = true
    private static let keyboardShortcutsDidChangeNotification = Notification.Name("KeyboardShortcuts_shortcutByNameDidChange")

    private enum StorageMode {
        case name
        case binding
    }

    private let minimumWidth = 130.0
    private let storageMode: StorageMode
    private let defaults: UserDefaults
    private var onChange: ((AssignedShortcut?) -> Void)?
    private var bindingShortcut: AssignedShortcut?
    private var canBecomeKey = false
    private var isUpdatingDisplay = false
    private var isRecording = false
    private var pendingModifier: ModifierDoubleTap?
    private var pendingResetTask: Task<Void, Never>?
    private var detector = ModifierDoubleTapDetector()
    private var eventMonitor: AnyObject?
    private var shortcutsNameChangeObserver: NSObjectProtocol?
    private var doubleTapChangeObserver: NSObjectProtocol?
    private var windowDidResignKeyObserver: NSObjectProtocol?
    private var windowDidBecomeKeyObserver: NSObjectProtocol?
    private var cancelButton: NSButtonCell?

    /// Injectable for deterministic tests so real input activity during test runs does not interfere.
    var activityProvider: () -> ModifierDoubleTapDetector.ActivitySnapshot = { .current() }

    var conflictPolicy = KeyboardShortcuts.ConflictPolicy(menuItem: .warn, systemShortcut: .warn)

    var locale: Locale = .current {
        didSet {
            guard locale != oldValue else { return }
            updatePlaceholder()
            updateAccessibilityValue()
        }
    }

    var shortcutName: KeyboardShortcuts.Name {
        didSet {
            guard storageMode == .name, shortcutName != oldValue else { return }
            updateDisplay()
        }
    }

    var shortcut: AssignedShortcut? {
        get { currentShortcut }
        set {
            guard newValue != currentShortcut else { return }
            storeShortcut(newValue)
            updateDisplay()
        }
    }

    override var canBecomeKeyView: Bool { canBecomeKey }

    override var intrinsicContentSize: CGSize {
        var size = super.intrinsicContentSize
        size.width = minimumWidth
        return size
    }

    /// Mirrors `RecorderCocoa`'s macOS 27 centering fix: center text across the full field width rather than
    /// only the region left of the cancel button.
    override func layout() {
        super.layout()
        guard #available(macOS 27, *) else { return }
        for subview in subviews {
            let className = NSStringFromClass(type(of: subview))
            guard className.contains("ClipView") || className.contains("SimpleLabel") else { continue }
            let rightInset = bounds.width - subview.frame.maxX
            guard rightInset > subview.frame.minX else { continue }
            subview.frame = NSRect(
                x: rightInset,
                y: subview.frame.minY,
                width: bounds.width - rightInset * 2,
                height: subview.frame.height
            )
        }
    }

    private var showsCancelButton: Bool {
        get { (cell as? NSSearchFieldCell)?.cancelButtonCell != nil }
        set {
            (cell as? NSSearchFieldCell)?.cancelButtonCell = newValue ? cancelButton : nil
        }
    }

    init(
        for name: KeyboardShortcuts.Name,
        defaults: UserDefaults = .standard,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.shortcutName = name
        self.defaults = defaults
        self.onChange = onChange
        self.storageMode = .name
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 24))
        configureView()
        updateDisplay()
        setUpObservers()
    }

    init(
        shortcut: AssignedShortcut?,
        defaults: UserDefaults = .standard,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.shortcutName = KeyboardShortcuts.Name("")
        self.defaults = defaults
        self.onChange = onChange
        self.storageMode = .binding
        self.bindingShortcut = shortcut
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 24))
        configureView()
        updateDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        removeObserver(&shortcutsNameChangeObserver)
        removeObserver(&doubleTapChangeObserver)
        removeObserver(&windowDidResignKeyObserver)
        removeObserver(&windowDidBecomeKeyObserver)
        endRecording()
    }

    func setOnChange(_ handler: ((AssignedShortcut?) -> Void)?) {
        onChange = handler
    }

    private func configureView() {
        delegate = self
        alignment = .center
        (cell as? NSSearchFieldCell)?.searchButtonCell = nil
        wantsLayer = true
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        cancelButton = (cell as? NSSearchFieldCell)?.cancelButtonCell
        updatePlaceholder()
    }

    private var currentShortcut: AssignedShortcut? {
        switch storageMode {
        case .name:
            HotkeyCenter.assignedShortcut(for: shortcutName, in: defaults)
        case .binding:
            bindingShortcut
        }
    }

    private func storeShortcut(_ shortcut: AssignedShortcut?) {
        switch storageMode {
        case .name:
            HotkeyCenter.setAssignedShortcut(shortcut, for: shortcutName, in: defaults)
        case .binding:
            bindingShortcut = shortcut
        }
    }

    private func updateDisplay() {
        isUpdatingDisplay = true
        defer { isUpdatingDisplay = false }
        if let pendingModifier {
            stringValue = ""
            placeholderString = "\(pendingModifier.singleSymbol)…"
            showsCancelButton = false
        } else {
            stringValue = currentShortcut?.displayString ?? ""
            updatePlaceholder()
            showsCancelButton = !stringValue.isEmpty
        }
        updateAccessibilityValue()
    }

    private func updatePlaceholder() {
        guard pendingModifier == nil else { return }
        let key: String.LocalizationValue = isRecording ? "Press Shortcut" : "Record Shortcut"
        placeholderString = localized(key)
    }

    override func accessibilityValue() -> String? {
        if let pendingModifier {
            return "\(pendingModifier.singleSymbol)…"
        }
        if case .doubleTap(let tap) = currentShortcut {
            return tap.accessibilityDescription(locale: locale)
        }
        return super.accessibilityValue()
    }

    private func updateAccessibilityValue() {
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func setUpObservers() {
        guard storageMode == .name else { return }

        shortcutsNameChangeObserver = NotificationCenter.default.addObserver(
            forName: Self.keyboardShortcutsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let changedName = notification.userInfo?["name"] as? KeyboardShortcuts.Name
            Task { @MainActor [weak self] in
                guard let self else { return }
                if changedName == nil || changedName == self.shortcutName {
                    self.updateDisplay()
                }
            }
        }

        doubleTapChangeObserver = NotificationCenter.default.addObserver(
            forName: .modifierDoubleTapShortcutsDidChange,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let changedName = notification.userInfo?["name"] as? KeyboardShortcuts.Name
            Task { @MainActor [weak self] in
                guard let self else { return }
                if changedName == nil || changedName == self.shortcutName {
                    self.updateDisplay()
                }
            }
        }
    }

    private func removeObserver(_ observer: inout NSObjectProtocol?) {
        guard let existing = observer else { return }
        NotificationCenter.default.removeObserver(existing)
        observer = nil
    }

    private func preventBecomingKey() {
        canBecomeKey = false
        Task { @MainActor [weak self] in
            self?.canBecomeKey = true
        }
    }

    override func viewDidMoveToWindow() {
        guard let window else {
            removeObserver(&windowDidResignKeyObserver)
            removeObserver(&windowDidBecomeKeyObserver)
            endRecording()
            return
        }

        removeObserver(&windowDidResignKeyObserver)
        removeObserver(&windowDidBecomeKeyObserver)

        windowDidResignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let window = self.window else { return }
                self.endRecording()
                window.makeFirstResponder(nil)
            }
        }

        windowDidBecomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.preventBecomingKey()
            }
        }

        preventBecomingKey()
    }

    override func becomeFirstResponder() -> Bool {
        guard window != nil else { return false }
        let became = super.becomeFirstResponder()
        guard became else { return false }

        beginRecording()
        return true
    }

    private func beginRecording() {
        if Self.activeRecorder == nil {
            Self.previousKeyboardShortcutsEnabled = KeyboardShortcuts.isEnabled
        }
        Self.activeRecorder = self
        KeyboardShortcuts.isEnabled = false
        ModifierDoubleTapMonitor.isPausedForRecording = true

        isRecording = true
        pendingModifier = nil
        pendingResetTask?.cancel()
        pendingResetTask = nil
        detector.reset()

        updateDisplay()
        hideCaret()

        stopEventMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseUp, .rightMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            return self.processRecordingEvent(event)
        } as AnyObject?
    }

    func endRecording() {
        stopEventMonitor()
        pendingResetTask?.cancel()
        pendingResetTask = nil
        pendingModifier = nil
        detector.reset()
        isRecording = false
        updateDisplay()
        restoreCaret()

        guard Self.activeRecorder === self else { return }
        Self.activeRecorder = nil
        KeyboardShortcuts.isEnabled = Self.previousKeyboardShortcutsEnabled
        ModifierDoubleTapMonitor.isPausedForRecording = false
    }

    private func stopEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    /// Handles one event while recording; exposed internally so unit tests can drive the recorder directly.
    func processRecordingEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseUp || event.type == .rightMouseUp {
            let clickPoint = convert(event.locationInWindow, from: nil)
            let clickMargin = 3.0
            if !isMousePoint(clickPoint, in: bounds.insetBy(dx: -clickMargin, dy: -clickMargin)) {
                endRecording()
                blur()
            }
            return event
        }

        if event.type == .flagsChanged {
            let outcome = detector.handleFlagsChanged(
                flags: event.modifierFlags,
                keyCode: event.keyCode,
                timestamp: event.timestamp,
                activity: activityProvider()
            )
            switch outcome {
            case .none:
                return event
            case .pending(let modifier):
                showPendingDoubleTap(modifier)
                return event
            case .cancelled:
                clearPendingDoubleTap()
                return event
            case .triggered(let modifier):
                clearPendingDoubleTap(updateUI: false)
                commitRecordedShortcut(.doubleTap(modifier))
                return nil
            }
        }

        guard event.type == .keyDown else { return event }

        // Any regular key press aborts an in-progress modifier double-tap.
        detector.cancelForInterveningEvent()
        if pendingModifier != nil {
            clearPendingDoubleTap()
        }

        let modifiers = normalizedModifiers(from: event.modifierFlags)
        if modifiers.isEmpty {
            switch event.specialKey {
            case .tab:
                endRecording()
                blur()
                return event
            case .delete, .deleteForward, .backspace:
                clearRecordedShortcut()
                return nil
            default:
                break
            }
            if event.keyCode == UInt16(kVK_Escape) {
                endRecording()
                blur()
                return nil
            }
        }

        // Shift alone is disallowed without another modifier or a function key (matching RecorderCocoa).
        guard !modifiers.subtracting([.shift, .function]).isEmpty || isFunctionKey(event.specialKey),
              let regular = KeyboardShortcuts.Shortcut(event: event) else {
            NSSound.beep()
            return nil
        }

        if let menuItem = mainMenuItemMatching(regular) {
            let title = localizedFormat(
                "This shortcut cannot be used because it is already used by the menu item “%@”.",
                menuItem.title
            )
            guard handleConflict(conflictPolicy.menuItem, title: title) else { return nil }
        }

        if regular.isTakenBySystem {
            let title = localized("This shortcut cannot be used because it is already used by a system-wide keyboard shortcut.")
            let message = localized("Most system-wide keyboard shortcuts can be changed in System Settings › Keyboard › Keyboard Shortcuts.")
            guard handleConflict(conflictPolicy.systemShortcut, title: title, message: message) else { return nil }
        }

        commitRecordedShortcut(.keys(regular))
        return nil
    }

    private func showPendingDoubleTap(_ modifier: ModifierDoubleTap) {
        pendingResetTask?.cancel()
        pendingModifier = modifier
        updateDisplay()
        hideCaret()

        let timeout = detector.maxDoubleTapInterval
        pendingResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.pendingModifier == modifier else { return }
            self.detector.reset()
            self.clearPendingDoubleTap()
        }
    }

    private func clearPendingDoubleTap(updateUI: Bool = true) {
        pendingResetTask?.cancel()
        pendingResetTask = nil
        guard pendingModifier != nil else { return }
        pendingModifier = nil
        if updateUI {
            updateDisplay()
            hideCaret()
        }
    }

    private func commitRecordedShortcut(_ assigned: AssignedShortcut) {
        saveShortcut(assigned)
        endRecording()
        blur()
    }

    private func clearRecordedShortcut() {
        clearPendingDoubleTap(updateUI: false)
        saveShortcut(nil)
        updateDisplay()
        focus()
        hideCaret()
    }

    private func saveShortcut(_ assigned: AssignedShortcut?) {
        storeShortcut(assigned)
        onChange?(assigned)
    }

    // MARK: - NSSearchFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !isUpdatingDisplay else { return }
        if stringValue.isEmpty {
            clearPendingDoubleTap(updateUI: false)
            detector.reset()
            saveShortcut(nil)
            showsCancelButton = false
            updatePlaceholder()
            updateAccessibilityValue()
            focus()
            hideCaret()
        } else {
            showsCancelButton = true
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        restoreCaret()
        // AppKit (macOS 26/27) may briefly end and restart field editing when placeholderString changes.
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let editor = currentEditor(), window?.firstResponder === editor {
                hideCaret()
                return
            }
            endRecording()
        }
    }

    // MARK: - Conflict Handling

    private func mainMenuItemMatching(_ shortcut: KeyboardShortcuts.Shortcut) -> NSMenuItem? {
        guard shortcut != currentShortcut?.regularShortcut,
              let mainMenu = NSApp?.mainMenu else {
            return nil
        }
        return Self.findMenuItem(matching: shortcut, in: mainMenu)
    }

    private static func findMenuItem(matching shortcut: KeyboardShortcuts.Shortcut, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            var keyEquivalent = item.keyEquivalent
            var modifierMask = item.keyEquivalentModifierMask
            if shortcut.modifiers.contains(.shift), keyEquivalent.lowercased() != keyEquivalent {
                keyEquivalent = keyEquivalent.lowercased()
                modifierMask.insert(.shift)
            }
            if shortcut.nsMenuItemKeyEquivalent == keyEquivalent, shortcut.modifiers == modifierMask {
                return item
            }
            if let submenu = item.submenu, let match = findMenuItem(matching: shortcut, in: submenu) {
                return match
            }
        }
        return nil
    }

    private func handleConflict(
        _ behavior: KeyboardShortcuts.ConflictBehavior,
        title: String,
        message: String? = nil
    ) -> Bool {
        switch behavior {
        case .block:
            showConflictAlert(title: title, message: message, buttonTitles: [localized("OK")])
            return false
        case .warn:
            let response = showConflictAlert(
                title: title,
                message: message,
                buttonTitles: [localized("OK"), localized("Use Anyway")]
            )
            return response == .alertSecondButtonReturn
        case .allow:
            return true
        }
    }

    @discardableResult
    private func showConflictAlert(
        title: String,
        message: String?,
        buttonTitles: [String]
    ) -> NSApplication.ModalResponse {
        let hostWindow = window
        endRecording()
        blur()

        let alert = NSAlert()
        alert.messageText = title
        alert.alertStyle = .warning
        if let message { alert.informativeText = message }
        for buttonTitle in buttonTitles {
            alert.addButton(withTitle: buttonTitle)
        }

        let response: NSApplication.ModalResponse
        if let hostWindow {
            alert.beginSheetModal(for: hostWindow) { returnCode in
                NSApp.stopModal(withCode: returnCode)
            }
            response = NSApp.runModal(for: hostWindow)
        } else {
            response = alert.runModal()
        }

        focus()
        return response
    }

    // MARK: - Helpers

    private func normalizedModifiers(from flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])
    }

    private func isFunctionKey(_ key: NSEvent.SpecialKey?) -> Bool {
        guard let key else { return false }
        return Self.functionKeys.contains(key)
    }

    private static let functionKeys: Set<NSEvent.SpecialKey> = [
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10,
        .f11, .f12, .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20,
        .f21, .f22, .f23, .f24, .f25, .f26, .f27, .f28, .f29, .f30,
        .f31, .f32, .f33, .f34, .f35,
    ]

    private func hideCaret() {
        (currentEditor() as? NSTextView)?.insertionPointColor = .clear
    }

    private func restoreCaret() {
        (currentEditor() as? NSTextView)?.insertionPointColor = .labelColor
    }

    private func focus() {
        window?.makeFirstResponder(self)
    }

    private func blur() {
        window?.makeFirstResponder(nil)
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }

    private func localizedFormat(_ key: String.LocalizationValue, _ arg: String) -> String {
        String(format: localized(key), locale: locale, arg)
    }
}

/// SwiftUI shortcut recorder supporting both standard `KeyboardShortcuts` combos and double-tap modifiers.
struct ShortcutRecorder: NSViewRepresentable {
    private enum Source {
        case name(KeyboardShortcuts.Name)
        case binding(Binding<AssignedShortcut?>)
    }

    private let source: Source
    private let onChange: ((AssignedShortcut?) -> Void)?

    init(
        for name: KeyboardShortcuts.Name,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.source = .name(name)
        self.onChange = onChange
    }

    init(
        shortcut: Binding<AssignedShortcut?>,
        onChange: ((AssignedShortcut?) -> Void)? = nil
    ) {
        self.source = .binding(shortcut)
        self.onChange = onChange
    }

    final class Coordinator {
        var binding: Binding<AssignedShortcut?>?
        var onChange: ((AssignedShortcut?) -> Void)?

        init(binding: Binding<AssignedShortcut?>?, onChange: ((AssignedShortcut?) -> Void)?) {
            self.binding = binding
            self.onChange = onChange
        }

        func handleChange(_ shortcut: AssignedShortcut?) {
            binding?.wrappedValue = shortcut
            onChange?(shortcut)
        }
    }

    func makeCoordinator() -> Coordinator {
        let binding: Binding<AssignedShortcut?>? = if case .binding(let value) = source { value } else { nil }
        return Coordinator(binding: binding, onChange: onChange)
    }

    func makeNSView(context: Context) -> ShortcutRecorderField {
        let coordinator = context.coordinator
        let field: ShortcutRecorderField = switch source {
        case .name(let name):
            ShortcutRecorderField(for: name) { coordinator.handleChange($0) }
        case .binding(let binding):
            ShortcutRecorderField(shortcut: binding.wrappedValue) { coordinator.handleChange($0) }
        }
        field.locale = context.environment.locale
        return field
    }

    func updateNSView(_ nsView: ShortcutRecorderField, context: Context) {
        let coordinator = context.coordinator
        coordinator.onChange = onChange
        nsView.locale = context.environment.locale

        switch source {
        case .name(let name):
            nsView.shortcutName = name
        case .binding(let binding):
            coordinator.binding = binding
            if nsView.shortcut != binding.wrappedValue {
                nsView.shortcut = binding.wrappedValue
            }
        }
    }
}
