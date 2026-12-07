import OMSCore
import SwiftUI

/// Settings › Quick Access: where the cards stand, how large they are, and whether they close by themselves. A corner
/// and a size are chosen here; cards moved or resized by hand show Custom.
struct QuickAccessSettingsView: View {
    @Bindable var settings: SettingsStore

    /// A corner, or nil (Custom) for cards moved in from one; choosing a corner puts them back in it.
    private var position: Binding<QuickAccessCorner?> {
        Binding(
            get: { settings.quickAccessOffset == .zero ? settings.quickAccessCorner : nil },
            set: { corner in
                guard let corner else { return }
                settings.quickAccessCorner = corner
                settings.quickAccessOffset = .zero
            }
        )
    }

    /// A named size, or nil (Custom) for a width dragged out on a card.
    private var size: Binding<QuickAccessSize?> {
        Binding(
            get: { settings.quickAccessSize.isPreset ? settings.quickAccessSize : nil },
            set: { size in if let size { settings.quickAccessSize = size } }
        )
    }

    var body: some View {
        SettingsPane {
            SettingsRow(String(localized: "Position", bundle: .module), help: [
                HelpTopic(String(localized: "Move and resize the cards", bundle: .module), Text("Hold Option and drag a card to put the cards anywhere on the screen: they keep to the nearest corner, coming in from its side and growing away from it, and Position shows Custom. Drag a card’s inner edge, the side away from the screen’s edge, to make the cards any width; Size then shows Custom. Choosing a position or a size here puts them back.", bundle: .module)),
                HelpTopic(String(localized: "Show on the display with the pointer", bundle: .module), Text("Cards stand on the display the capture was taken on. With this on they stand on the display where the pointer is when the capture is taken.", bundle: .module)),
            ]) {
                Picker(selection: position) {
                    Text("Bottom Left", bundle: .module).tag(QuickAccessCorner?.some(.bottomLeft))
                    Text("Bottom Right", bundle: .module).tag(QuickAccessCorner?.some(.bottomRight))
                    Text("Top Left", bundle: .module).tag(QuickAccessCorner?.some(.topLeft))
                    Text("Top Right", bundle: .module).tag(QuickAccessCorner?.some(.topRight))
                    if settings.quickAccessOffset != .zero {
                        Text("Custom", bundle: .module).tag(QuickAccessCorner?.none)
                    }
                } label: {
                    Text("Position", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Size", bundle: .module)) {
                Picker(selection: size) {
                    Text("Small", bundle: .module).tag(QuickAccessSize?.some(.small))
                    Text("Medium", bundle: .module).tag(QuickAccessSize?.some(.medium))
                    Text("Large", bundle: .module).tag(QuickAccessSize?.some(.large))
                    if !settings.quickAccessSize.isPreset {
                        Text("Custom", bundle: .module).tag(QuickAccessSize?.none)
                    }
                } label: {
                    Text("Size", bundle: .module)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow(String(localized: "Display", bundle: .module)) {
                Toggle(isOn: $settings.quickAccessOnPointerDisplay) {
                    Text("Show on the display with the pointer", bundle: .module)
                }
            }
            SettingsRow(String(localized: "Auto-hide", bundle: .module), help: [
                HelpTopic(
                    String(localized: "Automatically hide at screen edge", bundle: .module),
                    Text("Slides Quick Access cards to the edge of the screen when you’re not using them, leaving a narrow edge visible. Move the pointer to the edge to slide them back out.", bundle: .module)
                ),
            ]) {
                Toggle(isOn: $settings.quickAccessAutoHidesAtEdge) {
                    Text("Automatically hide at screen edge", bundle: .module)
                }
            }

            SettingsDivider()

            SettingsRow(String(localized: "Close cards", bundle: .module), help: [
                HelpTopic(String(localized: "Close cards", bundle: .module), Text("Cards close after 3 seconds by default. A card waits while the pointer is over it, its menu is open, it is being dragged, a preview shows it, it has the keyboard, the editor has its capture open, or its upload is going. It then has at least 4 seconds more, or the selected delay if shorter. Close leaves the capture in Capture History, unless History is set to Never in General, when a card that was not saved takes its capture with it; Save and Close also saves a copy to the folder chosen in General, without asking for a name, and keeps the card if that fails.", bundle: .module)),
                HelpTopic(String(localized: "Close card after action", bundle: .module), Text("Closes a card after copying, saving, pinning, printing, sharing, or dragging it out. Turn this off to keep cards open for multiple actions, or hold Option while clicking Copy or Save.", bundle: .module)),
            ]) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Picker(selection: $settings.quickAccessCloseAfter) {
                            ForEach(SettingsStore.quickAccessCloseDelays, id: \.self) { seconds in
                                if seconds == 0 {
                                    Text("Never", bundle: .module).tag(seconds)
                                } else if seconds == 1 {
                                    Text("After 1 second", bundle: .module).tag(seconds)
                                } else {
                                    Text("After \(seconds) seconds", bundle: .module).tag(seconds)
                                }
                            }
                        } label: {
                            Text("Close cards", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Picker(selection: $settings.quickAccessCloseAction) {
                            Text("Close", bundle: .module).tag(QuickAccessCloseAction.close)
                            Text("Save and close", bundle: .module).tag(QuickAccessCloseAction.saveAndClose)
                        } label: {
                            Text("When the time is up", bundle: .module)
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(settings.quickAccessCloseAfter == 0)
                    }
                    Toggle(isOn: $settings.quickAccessClosesAfterAction) {
                        Text("Close card after action", bundle: .module)
                    }
                    if settings.quickAccessPreferences.closingDiscardsUnsavedCaptures(history: settings.historyRetention) {
                        SettingsWarning(Text("History is off: a card that closes unsaved takes its capture with it.", bundle: .module))
                    }
                }
            }
        }
    }
}
