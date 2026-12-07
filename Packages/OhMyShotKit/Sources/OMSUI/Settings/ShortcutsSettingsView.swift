import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import SwiftUI

struct ShortcutsSettingsView: View {
    let settings: SettingsStore
    let customShortcuts: CustomCaptureShortcutStore
    let destinations: UploadDestinationStore
    let backgrounds: SettingsDependencies.Backgrounds
    /// Whether the formula pack is installed, read as the pane opens.
    let hasFormulaPack: () -> Bool
    private let resetShortcuts: () -> Void

    @Environment(SettingsSearchTarget.self) private var searchTarget: SettingsSearchTarget?
    @State private var clashesByShortcut: [CaptureShortcut: SystemScreenshotKeys.Clash] = [:]
    @State private var customClashesByID: [UUID: String] = [:]
    @State private var clearedNotice: (target: KeyboardShortcuts.Name, message: String)?
    @State private var noticeTask: Task<Void, Never>?
    @State private var confirmsReset = false
    @State private var editing: EditorSession?
    @State private var removing: CustomCaptureShortcut?
    @State private var backgroundNames: [UUID: String] = [:]

    private struct EditorSession: Identifiable {
        let id = UUID()
        let shortcut: CustomCaptureShortcut
        let isNew: Bool
    }

    #if DEBUG
    private static var defaultProfile: HotkeyCenter.Profile { .development }
    #else
    private static var defaultProfile: HotkeyCenter.Profile { .release }
    #endif

    /// Docs/keyboard.md: the keys of every surface, the capture overlay's by purpose to the editor's and History's.
    static let keyboardReference = URL(string: "https://github.com/MMFoundation/ohmyshot/blob/main/Docs/keyboard.md")!

    private static var customShortcutsTitle: String {
        String(localized: "Custom shortcuts", bundle: .module)
    }

    init(
        settings: SettingsStore = SettingsStore(),
        customShortcuts: CustomCaptureShortcutStore = CustomCaptureShortcutStore(),
        destinations: UploadDestinationStore,
        backgrounds: SettingsDependencies.Backgrounds = .none,
        resetShortcuts: (() -> Void)? = nil,
        hasFormulaPack: @escaping () -> Bool
    ) {
        self.settings = settings
        self.customShortcuts = customShortcuts
        self.destinations = destinations
        self.backgrounds = backgrounds
        self.resetShortcuts = resetShortcuts ?? {
            HotkeyCenter(profile: Self.defaultProfile).resetToDefaults(clearingConflictsOn: customShortcuts.shortcuts)
        }
        self.hasFormulaPack = hasFormulaPack
    }

    /// The shortcuts in the order of `CaptureShortcut`, split into the pane's groups. Those that upload are left
    /// out until a destination is set up, as every upload entry is left out of the capture interface, and Capture
    /// Formula until the formula pack is installed, unless a key was chosen for one: it stays listed to be changed or
    /// cleared.
    static func groups(hasDestination: Bool, hasFormulaPack: Bool = false, hasKey: (CaptureShortcut) -> Bool) -> [[CaptureShortcut]] {
        let listed = CaptureShortcut.allCases.filter { shortcut in
            shortcut.isAvailable && (hasDestination || !shortcut.needsUploadDestination || hasKey(shortcut))
                && (hasFormulaPack || !shortcut.needsFormulaPack || hasKey(shortcut))
        }
        return Dictionary(grouping: listed, by: \.group)
            .sorted { $0.key < $1.key }
            .map(\.value)
    }

    /// Resolves human-readable titles for both built-in and custom shortcut names.
    static func shortcutTitles(
        for names: [KeyboardShortcuts.Name],
        customShortcuts: [CustomCaptureShortcut] = []
    ) -> [String] {
        names.compactMap { name in
            if let builtIn = CaptureShortcut(rawValue: name.rawValue) {
                return builtIn.title
            }
            if let customID = CustomCaptureShortcut.customID(fromShortcutName: name.rawValue) {
                return customShortcuts.first { $0.id == customID }?.displayTitle
            }
            return nil
        }
    }

    /// Formats the inline notice shown when assigning keys clears them from other actions.
    static func clearedNoticeText(
        for cleared: [KeyboardShortcuts.Name],
        customShortcuts: [CustomCaptureShortcut] = []
    ) -> String? {
        let titles = shortcutTitles(for: cleared, customShortcuts: customShortcuts)
        guard !titles.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: titles)
        return String(localized: "Cleared shortcut from \(list).", bundle: .module)
    }

    var body: some View {
        let hasDestination = destinations.defaultDestination != nil
        let groups = Self.groups(hasDestination: hasDestination, hasFormulaPack: hasFormulaPack()) {
            HotkeyCenter.hasShortcut(for: $0.name)
        }
        SettingsPane(alignment: .leading, spacing: 8) {
            customShortcutsSection
            SettingsDivider()
            builtInGroups(groups)
            SettingsDivider()
            footerSection
        }
        .onAppear {
            refreshBackgroundNames()
            refreshClashes()
        }
        .onDisappear {
            noticeTask?.cancel()
            noticeTask = nil
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                refreshClashes()
            }
        }
        .sheet(item: $editing) { session in
            CustomCaptureShortcutEditor(
                initial: session.shortcut,
                isNew: session.isNew,
                settings: settings,
                store: customShortcuts,
                hasDestination: destinations.defaultDestination != nil,
                backgrounds: backgrounds,
                onSaved: { saved, cleared in
                    refreshBackgroundNames()
                    showClearedNotice(for: cleared, assignedTo: saved.keyboardShortcutName)
                    refreshClashes()
                },
                close: { editing = nil }
            )
            .id(session.id)
        }
        .confirmationDialog(
            removing.map { Text("Remove “\($0.displayTitle)”?", bundle: .module) } ?? Text(verbatim: ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { shortcut in
            Button(role: .destructive) {
                removeShortcut(shortcut)
            } label: {
                Text("Remove", bundle: .module)
            }
        } message: { _ in
            Text("Its shortcut keys and per-shortcut capture settings will be removed.", bundle: .module)
        }
        .confirmationDialog(
            Text("Reset all shortcuts to their defaults?", bundle: .module),
            isPresented: $confirmsReset,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                performReset()
            } label: {
                Text("Reset", bundle: .module)
            }
        } message: {
            if customShortcuts.shortcuts.isEmpty {
                Text("Custom shortcuts will be cleared and default shortcuts will be restored.", bundle: .module)
            } else {
                Text("Built-in shortcuts will be restored to their defaults. Your custom capture shortcuts will be kept, with any conflicting keys cleared.", bundle: .module)
            }
        }
    }

    // MARK: - Custom Capture Shortcuts

    @ViewBuilder
    private var customShortcutsSection: some View {
        let title = Self.customShortcutsTitle
        GridRow {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(searchTarget?.lit == title ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityAddTraits(.isHeader)
                    .id(title)
                Spacer()
                GroupHelp([
                    HelpTopic(
                        title,
                        Text("Create as many capture shortcuts as you want with their own capture mode, pointer visibility, freeze, selection shape or fixed size, magnifier, format, and after-capture actions. Anything left on Default inherits your global settings.", bundle: .module)
                    ),
                ])
            }
            .gridCellColumns(2)
            .gridColumnAlignment(.leading)
            .padding(.bottom, 2)
        }

        GridRow {
            VStack(alignment: .leading, spacing: 10) {
                if customShortcuts.shortcuts.isEmpty {
                    Text("Create capture shortcuts with per-shortcut overrides for pointer, selection, format, and after-capture actions.", bundle: .module)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    customShortcutList
                }
                Button {
                    editing = EditorSession(shortcut: CustomCaptureShortcut(), isNew: true)
                } label: {
                    Label {
                        Text("New Capture Shortcut…", bundle: .module)
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
            .gridCellColumns(2)
            .gridColumnAlignment(.leading)
        }
    }

    private var customShortcutList: some View {
        let items = customShortcuts.shortcuts
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, shortcut in
                if index > 0 { Divider() }
                CustomShortcutRow(
                    shortcut: shortcut,
                    summary: shortcut.summaryItems(backgroundName: { backgroundNames[$0] }).joined(separator: " · "),
                    clashKeys: customClashesByID[shortcut.id],
                    clearedNotice: clearedNotice?.target == shortcut.keyboardShortcutName ? clearedNotice?.message : nil,
                    canMoveUp: index > 0,
                    canMoveDown: index + 1 < items.count,
                    onRecord: { handleRecordedShortcut($0, for: shortcut.keyboardShortcutName) },
                    edit: { editing = EditorSession(shortcut: shortcut, isNew: false) },
                    duplicate: {
                        customShortcuts.duplicate(id: shortcut.id)
                        refreshClashes()
                    },
                    moveUp: { customShortcuts.move(id: shortcut.id, direction: .up) },
                    moveDown: { customShortcuts.move(id: shortcut.id, direction: .down) },
                    remove: { removing = shortcut }
                )
            }
        }
        .frame(maxWidth: .infinity)
        .settingsWell()
    }

    // MARK: - Built-in Shortcuts

    @ViewBuilder
    private func builtInGroups(_ groups: [[CaptureShortcut]]) -> some View {
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 {
                SettingsDivider()
            }
            if let groupTitle = groups[index].first?.groupTitle {
                GridRow {
                    Text(verbatim: groupTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .gridCellColumns(2)
                        .gridColumnAlignment(.leading)
                        .padding(.top, index == 0 ? 0 : 2)
                        .padding(.bottom, 2)
                }
            }
            ForEach(groups[index], id: \.self) { shortcut in
                SettingsRow(shortcut.title) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            ShortcutRecorder(for: shortcut.name) { assigned in
                                handleRecordedShortcut(assigned, for: shortcut.name)
                            }
                            // The label beside it isn't tied to it, so VoiceOver would hear only "Record Shortcut".
                            .accessibilityLabel(Text(shortcut.title))

                            if let clash = clashesByShortcut[shortcut] {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .help(String(localized: "\(clash.keys) is currently assigned to macOS Screenshots in System Settings.", bundle: .module))
                                    .accessibilityLabel(Text("Conflicts with macOS Screenshots (\(clash.keys))", bundle: .module))
                            }
                        }
                        if let notice = clearedNotice, notice.target == shortcut.name {
                            Text(notice.message)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Choose Use Anyway to override an app menu shortcut. Assigning the same shortcut to another action removes its previous assignment.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Double-tap ⌘, ⌥, ⌃, or ⇧ while recording to use a modifier key on its own.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("macOS keeps ⇧⌘3, ⇧⌘4, and ⇧⌘5 until you turn them off in Keyboard Settings.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    } label: {
                        Text("Open Keyboard Settings", bundle: .module)
                    }
                    .buttonStyle(.link)
                    // Every key OhMyShot answers once something of it is open, which this pane's shortcuts open.
                    Link(destination: Self.keyboardReference) {
                        Text("Keyboard Reference", bundle: .module)
                    }
                }
                .font(.callout)
                Spacer()
                Button {
                    confirmsReset = true
                } label: {
                    Text("Reset Shortcuts…", bundle: .module)
                }
            }
            .padding(.top, 2)
        }
        .gridCellUnsizedAxes(.horizontal)
    }

    // MARK: - Helpers

    private func handleRecordedShortcut(_ shortcut: AssignedShortcut?, for target: KeyboardShortcuts.Name) {
        let cleared = HotkeyCenter.clearOtherAssignments(
            of: shortcut,
            keeping: target,
            among: HotkeyCenter.allShortcutNames(customShortcuts: customShortcuts.shortcuts)
        )
        showClearedNotice(for: cleared, assignedTo: target)
        refreshClashes()
    }

    private func removeShortcut(_ shortcut: CustomCaptureShortcut) {
        HotkeyCenter.removeCustomShortcutKeys(for: shortcut.id)
        customShortcuts.remove(id: shortcut.id)
        refreshClashes()
    }

    private func performReset() {
        resetShortcuts()
        noticeTask?.cancel()
        noticeTask = nil
        clearedNotice = nil
        refreshClashes()
    }

    private func refreshBackgroundNames() {
        backgroundNames = Dictionary(uniqueKeysWithValues: backgrounds.presets().map { ($0.id, $0.name) })
    }

    private func refreshClashes() {
        let hotKeys = SystemScreenshotKeys.readHotKeys()
        let clashes = SystemScreenshotKeys.clashes(
            hotKeys: hotKeys,
            bindings: SystemScreenshotKeys.currentBindings()
        )
        clashesByShortcut = Dictionary(
            clashes.filter(\.takenByMacOS).map { ($0.shortcut, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        customClashesByID = customClashes(hotKeys: hotKeys)
    }

    private func customClashes(hotKeys: [String: Any]?) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for shortcut in customShortcuts.shortcuts {
            if let assigned = KeyboardShortcuts.getShortcut(for: shortcut.keyboardShortcutName),
               let clash = SystemScreenshotKeys.clash(for: assigned, hotKeys: hotKeys),
               clash.takenByMacOS {
                result[shortcut.id] = clash.keys
            }
        }
        return result
    }

    private func showClearedNotice(for cleared: [KeyboardShortcuts.Name], assignedTo target: KeyboardShortcuts.Name) {
        noticeTask?.cancel()
        noticeTask = nil
        guard let message = Self.clearedNoticeText(for: cleared, customShortcuts: customShortcuts.shortcuts) else {
            if clearedNotice?.target == target { clearedNotice = nil }
            return
        }
        clearedNotice = (target, message)
        AccessibilityNotification.Announcement(message).post()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if clearedNotice?.target == target {
                clearedNotice = nil
            }
        }
    }
}

/// One user-defined custom capture shortcut row inside the Settings well.
private struct CustomShortcutRow: View {
    let shortcut: CustomCaptureShortcut
    let summary: String
    let clashKeys: String?
    let clearedNotice: String?
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onRecord: (AssignedShortcut?) -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let moveUp: () -> Void
    let moveDown: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: shortcut.mode.symbolName)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(shortcut.displayTitle)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .layoutPriority(1)

                Spacer(minLength: 6)

                ShortcutRecorder(for: shortcut.keyboardShortcutName, onChange: onRecord)
                    .accessibilityLabel(Text(shortcut.displayTitle))

                if let clashKeys {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help(String(localized: "\(clashKeys) is currently assigned to macOS Screenshots in System Settings.", bundle: .module))
                        .accessibilityLabel(Text("Conflicts with macOS Screenshots (\(clashKeys))", bundle: .module))
                }

                Button(action: edit) {
                    Text("Edit…", bundle: .module)
                }
                .controlSize(.small)

                SettingsMoreMenu {
                    menuItems
                }
            }

            if let clearedNotice {
                Text(clearedNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 28)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: edit)
        .contextMenu {
            Button(action: edit) { Text("Edit…", bundle: .module) }
            Divider()
            menuItems
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button(action: duplicate) { Text("Duplicate", bundle: .module) }
        if canMoveUp || canMoveDown {
            Divider()
            Button(action: moveUp) { Text("Move Up", bundle: .module) }
                .disabled(!canMoveUp)
            Button(action: moveDown) { Text("Move Down", bundle: .module) }
                .disabled(!canMoveDown)
        }
        Divider()
        Button(role: .destructive, action: remove) { Text("Remove…", bundle: .module) }
    }
}

extension CaptureShortcut {
    /// Which group of the Shortcuts pane the shortcut is listed in.
    fileprivate var group: Int {
        switch self {
        case .captureArea, .annotateArea, .pinArea, .captureAreaAndCopy, .captureAreaAndSave, .captureAreaAndAnnotate, .captureAreaAndUpload, .captureFullscreen,
             .captureFullscreenAndUpload, .captureWindow, .capturePreviousArea, .allInOne, .selfTimer, .scrollingCapture:
            0
        case .recordScreen, .pauseRecording, .toggleRecordingMicrophone, .saveReplay:
            1
        case .captureText, .captureTextJoined, .captureFormula, .translateArea:
            2
        case .pickColor, .measure, .drawOnScreen, .screenGuides, .toggleDesktopIcons, .togglePins:
            3
        case .openHistory, .copyLatestCapture, .annotateLatestCapture, .openFromClipboard, .pinFromClipboard, .recognizeClipboard, .restoreRecentlyClosed, .controlQuickAccess:
            4
        }
    }

    fileprivate var groupTitle: String {
        switch group {
        case 0: String(localized: "Capture", bundle: .module)
        case 1: String(localized: "Recording", bundle: .module)
        case 2: String(localized: "Text", bundle: .module)
        case 3: String(localized: "Tools", bundle: .module)
        default: String(localized: "History & Clipboard", bundle: .module)
        }
    }
}
