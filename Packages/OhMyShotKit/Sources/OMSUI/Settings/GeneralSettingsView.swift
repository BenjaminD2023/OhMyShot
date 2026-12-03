import AppKit
import Foundation
import OMSCore
import OSLog
import SwiftUI

/// Settings › General: the app itself, the folder captures are saved to, and how long captures are kept.
struct GeneralSettingsView: View {
    @Bindable var settings: SettingsStore
    let openHistory: () -> Void
    var showOnboarding: () -> Void = {}
    let retention: RetentionSelection
    var updates: SettingsDependencies.Updates? = nil
    /// Additional cleanup after resetting preferences.
    var onReset: (() -> Void)? = nil
    /// The menu bar launcher's tiles, for Customize Tiles…; nil leaves the button out.
    var launcherTiles: (() -> LauncherTileChoices)? = nil
    @State private var customizesTiles = false
    @State private var launchAtLogin = false
    @State private var loadedLaunchAtLogin = false
    @State private var loginItemError: String?
    @State private var language = AppLanguage.chosen ?? ""
    @State private var confirmsReset = false

    var body: some View {
        SettingsPane {
            SettingsRow(String(localized: "Language", bundle: .module), help: help) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker(selection: $language) {
                        Text("System default", bundle: .module).tag("")
                        Divider()
                        ForEach(AppLanguage.available, id: \.self) { code in
                            Text(verbatim: AppLanguage.displayName(code)).tag(code)
                        }
                    } label: {
                        Text("Language", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: language) { _, code in
                        AppLanguage.chosen = code.isEmpty ? nil : code
                    }
                    if (language.isEmpty ? nil : language) != AppLanguage.atLaunch {
                        HStack(spacing: 8) {
                            Text("The new language shows after OhMyShot relaunches.", bundle: .module)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button {
                                Relauncher.relaunch()
                            } label: {
                                Text("Relaunch Now", bundle: .module)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Startup", bundle: .module)) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $launchAtLogin) {
                        Text("Launch at login", bundle: .module)
                    }
                    .task {
                        guard !loadedLaunchAtLogin else { return }
                        loadedLaunchAtLogin = true
                        launchAtLogin = LoginItem.isEnabled
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        guard loadedLaunchAtLogin else { return }
                        launchAtLogin = LoginItem.isEnabled
                    }
                    .onChange(of: launchAtLogin) { _, enabled in
                        guard loadedLaunchAtLogin, enabled != LoginItem.isEnabled else { return }
                        do {
                            try LoginItem.setEnabled(enabled)
                            loginItemError = nil
                        } catch {
                            Log.app.error("Launch at login couldn’t be turned \(enabled ? "on" : "off", privacy: .public): \(error.localizedDescription, privacy: .public)")
                            loginItemError = error.localizedDescription
                            launchAtLogin = LoginItem.isEnabled
                        }
                    }
                    if let loginItemError {
                        // What went wrong in the app's words, the system's own reason on the pointer, and where to do it.
                        SettingsWarning(Text("Couldn’t change Launch at login. You can turn OhMyShot on or off in System Settings.", bundle: .module))
                            .help(loginItemError)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            LoginItem.openSettings()
                        } label: {
                            Text("Open System Settings", bundle: .module)
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Menu bar", bundle: .module)) {
                HStack(spacing: 12) {
                    Toggle(isOn: $settings.showMenuBarIcon) {
                        Text("Show icon", bundle: .module)
                    }
                    if let launcherTiles {
                        Button {
                            customizesTiles = true
                        } label: {
                            Text("Customize Tiles…", bundle: .module)
                        }
                        .sheet(isPresented: $customizesTiles) {
                            LauncherTilesSheet(settings: settings, choices: launcherTiles())
                        }
                    }
                }
            }
            SettingsRow(String(localized: "Sound", bundle: .module)) {
                Toggle(isOn: $settings.playSounds) {
                    Text("Play sounds", bundle: .module)
                }
            }

            SettingsDivider()

            if let updates {
                let checks = updates.automaticallyChecks()
                let downloads = updates.automaticallyDownloads()
                SettingsRow(String(localized: "Updates", bundle: .module)) {
                    VStack(alignment: .leading, spacing: 6) {
                        UpdateCheckStatus(updates: updates.status)
                        Button(action: updates.check) {
                            Text("Check for Updates…", bundle: .module)
                        }
                        .disabled(!updates.canCheck())
                        Toggle(isOn: Binding(get: { checks }, set: { updates.setAutomaticallyChecks($0) })) {
                            Text("Automatically check for updates", bundle: .module)
                        }
                        Toggle(isOn: Binding(get: { downloads }, set: { updates.setAutomaticallyDownloads($0) })) {
                            Text("Automatically download and install updates", bundle: .module)
                        }
                        .disabled(!checks)
                    }
                }
            }

            SaveFolderRow(settings: settings, help: [
                HelpTopic(String(localized: "Save to", bundle: .module), Text("Screenshots, recordings, and text you save go to this folder.", bundle: .module)),
                HelpTopic(String(localized: "Delete captures immediately", bundle: .module), Text("Captures you delete from a Quick Access card or Capture History are erased instead of going to the Trash, so they can’t be put back. Undo still brings one back for the few seconds before it goes. A copy a card saved goes with it.", bundle: .module)),
            ])
            SettingsRow(String(localized: "Deleting", bundle: .module)) {
                Toggle(isOn: $settings.deletesCapturesImmediately) {
                    Text("Delete captures immediately", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Keep captures", bundle: .module)) {
                HStack(spacing: 8) {
                    Picker(selection: retention.binding) {
                        ForEach(HistoryRetention.allCases, id: \.self) { retention in
                            Text(retention.title).tag(retention)
                        }
                    } label: {
                        Text("Keep captures", bundle: .module)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button(action: openHistory) {
                        Text("Open Capture History", bundle: .module)
                    }
                }
            }

            SettingsDivider()

            SettingsRow(String(localized: "Usage Data", bundle: .module), help: [
                HelpTopic(
                    String(localized: "Send optional usage data", bundle: .module),
                    Text("Counts of the features you start each UTC day, how you start them, and what comes of them go to OhMyShot with a few settings, the app and macOS versions, the chip, how many displays, the app’s language, roughly how long OhMyShot has been installed, and how many of the past 28 days it was used, under a random ID that changes each UTC day. Captured content, recognized text, and file names stay out of these reports. Turning this off clears reports waiting to send.", bundle: .module)
                )
            ]) {
                Toggle(isOn: $settings.sendsUsageData) {
                    Text("Send optional usage data", bundle: .module)
                }
            }

            SettingsDivider()

            SettingsRow(String(localized: "Reset", bundle: .module)) {
                Button {
                    confirmsReset = true
                } label: {
                    Text("Reset to Default Settings…", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Getting Started", bundle: .module)) {
                Button(action: showOnboarding) {
                    Text("Show the Getting Started Guide…", bundle: .module)
                }
            }
        }
        .confirmingRetentionChange(retention)
        .confirmationDialog(
            Text("Reset all settings to their defaults?", bundle: .module),
            isPresented: $confirmsReset,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                settings.resetToDefaults()
                onReset?()
            } label: {
                Text("Reset", bundle: .module)
            }
        } message: {
            Text("Every choice in Settings goes back to how it was when OhMyShot was installed. Your shortcuts, upload destinations, cloud reading, language, usage data choice, approved apps, and capture history stay as they are.", bundle: .module)
        }
    }

    /// What the first group explains.
    private var help: [HelpTopic] {
        var topics = [HelpTopic(String(localized: "Language", bundle: .module), Text("OhMyShot can show itself in a language other than the system’s. Missing your language? Translations are welcome on GitHub.", bundle: .module))]
        if updates != nil { topics.append(UpdateCheckStatus.help) }
        topics.append(HelpTopic(String(localized: "Show icon", bundle: .module), Text("With the icon hidden, open OhMyShot again from Finder or Spotlight to come back here.", bundle: .module)))
        return topics
    }
}

/// Save to: the folder screenshots, recordings, and text are saved to, its path middle-truncated and Choose… beside it.
/// It is in General because every kind of capture shares it.
struct SaveFolderRow: View {
    @Bindable var settings: SettingsStore
    /// What the group the row heads explains.
    var help: [HelpTopic] = []

    var body: some View {
        SettingsRow(String(localized: "Save to", bundle: .module), help: help) {
            HStack(spacing: 8) {
                Text(path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .leading)
                    .fixedSize()
                    .help(path)
                Button {
                    choose()
                } label: {
                    Text("Choose…", bundle: .module)
                }
            }
        }
    }

    /// The folder's path, with the home folder as ~.
    private var path: String {
        Self.displayPath(settings.exportDirectory, home: NSHomeDirectory())
    }

    static func displayPath(_ directory: URL, home: String) -> String {
        var path = directory.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        var home = home
        if home.count > 1, home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.exportDirectory
        panel.prompt = String(localized: "Choose", bundle: .module)
        if panel.runModal() == .OK, let url = panel.url {
            settings.exportDirectory = url
        }
    }
}
