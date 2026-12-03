import AppKit
import OMSCore
import SwiftUI

/// Settings › General › Menu bar › Customize Tiles…: which tiles the menu bar launcher shows, in two lists as it groups
/// them, each tile with a checkbox, dragged into the order wanted. Every change is kept at once; Done only closes.
struct LauncherTilesSheet: View {
    @Bindable var settings: SettingsStore
    let choices: LauncherTileChoices
    @Environment(\.dismiss) private var dismiss
    @State private var capture: [LauncherTileChoice]
    @State private var tools: [LauncherTileChoice]

    init(settings: SettingsStore, choices: LauncherTileChoices) {
        self.settings = settings
        self.choices = choices
        let layout = settings.launcherTiles
        _capture = State(initialValue: layout.arranged(choices.capture, includingHidden: true, id: \.id))
        _tools = State(initialValue: layout.arranged(choices.tools, includingHidden: true, id: \.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Menu Bar Tiles", bundle: .module)
                .font(.headline)
            Text("Choose the tiles the menu bar shows, and drag them into the order you want. A command left out keeps its shortcut.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                Section {
                    rows($capture)
                } header: {
                    Text("Capture", bundle: .module)
                }
                if !tools.isEmpty {
                    Section {
                        rows($tools)
                    } header: {
                        Text("Tools", bundle: .module)
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .frame(height: 440)
            HStack {
                Button {
                    settings.launcherTiles = LauncherTileLayout()
                    capture = choices.capture
                    tools = choices.tools
                } label: {
                    Text("Restore Defaults", bundle: .module)
                }
                .disabled(settings.launcherTiles.isDefault)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Done", bundle: .module)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func rows(_ tiles: Binding<[LauncherTileChoice]>) -> some View {
        ForEach(tiles.wrappedValue) { tile in
            Toggle(isOn: shown(tile)) {
                Label {
                    Text(verbatim: tile.title)
                } icon: {
                    // One width for every symbol, so the names line up.
                    Image(systemName: tile.systemImage ?? "square.dashed")
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                }
            }
            // Dragging is out of VoiceOver's reach: the tile moves a place at a time instead.
            .accessibilityAction(named: Text("Move Up", bundle: .module)) { move(tile, by: -1, in: tiles) }
            .accessibilityAction(named: Text("Move Down", bundle: .module)) { move(tile, by: 1, in: tiles) }
        }
        .onMove { from, to in
            tiles.wrappedValue.move(fromOffsets: from, toOffset: to)
            keep()
        }
    }

    private func shown(_ tile: LauncherTileChoice) -> Binding<Bool> {
        Binding(
            get: { !settings.launcherTiles.hidden.contains(tile.id) },
            set: { shown in
                var layout = settings.launcherTiles
                if shown { layout.hidden.remove(tile.id) } else { layout.hidden.insert(tile.id) }
                settings.launcherTiles = layout
            }
        )
    }

    private func move(_ tile: LauncherTileChoice, by step: Int, in tiles: Binding<[LauncherTileChoice]>) {
        guard let index = tiles.wrappedValue.firstIndex(of: tile), tiles.wrappedValue.indices.contains(index + step) else { return }
        tiles.wrappedValue.swapAt(index, index + step)
        keep()
    }

    /// Keeps the order as the lists now stand, or none while it is the tiles' own.
    private func keep() {
        let order = (capture + tools).map(\.id)
        var layout = settings.launcherTiles
        layout.order = order == (choices.capture + choices.tools).map(\.id) ? [] : order
        settings.launcherTiles = layout
    }
}

#if DEBUG
/// Customize Tiles… in a window behind the wallpaper, for scripted pictures of it.
public enum LauncherTilesSheetDebug {
    private static var window: NSWindow?

    public static func render(settings: SettingsStore, choices: LauncherTileChoices, dark: Bool) -> NSWindow {
        window?.close()
        let host = NSHostingController(rootView: LauncherTilesSheet(settings: settings, choices: choices)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.center()
        window.orderFront(nil)
        self.window = window
        return window
    }

    public static func close() {
        window?.close()
        window = nil
    }
}
#endif
