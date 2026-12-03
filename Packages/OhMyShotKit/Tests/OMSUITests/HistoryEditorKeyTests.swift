import AppKit
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSUI

/// ⌘E in Capture History opens the editor, as on a card and a pin. The window takes the key itself, ahead of the main
/// menu, where ⌘E is Find's and would be swallowed by it.
@MainActor
struct HistoryEditorKeyTests {
    @Test func commandEAnnotatesTheSelectionAndIsLeftAloneWithNone() async throws {
        let suite = "OMSUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "HistoryEditorKeyTests-\(UUID().uuidString)"))
        var annotated: [UUID] = []
        let actions = HistoryActions(
            restore: { _ in }, copy: { _ in }, save: { _ in }, open: { _ in }, annotate: { annotated.append($0.id) }, reveal: { _ in },
            recognizeText: { _ in }, pin: { _ in }, moveToTrash: { _ in }
        )
        let model = HistoryModel(store: store, settings: SettingsStore(defaults: defaults), actions: actions)
        let items = (0..<2).map { HistoryItem(kind: .screenshot, pixelWidth: 10, pixelHeight: 10, appName: nil, fileName: "\($0).png") }
        model.items = items
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 920, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: HistoryView(model: model))
        window.layoutIfNeeded()
        defer { window.close() }
        let commandE = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "e", charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14
        ))
        // Nothing selected: the key is not History's, so Find keeps it in a text field.
        #expect(!window.performKeyEquivalent(with: commandE))
        #expect(annotated.isEmpty)

        model.click(items[1].id, modifiers: [])
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        #expect(window.performKeyEquivalent(with: commandE))
        #expect(annotated == [items[1].id])
    }
}
