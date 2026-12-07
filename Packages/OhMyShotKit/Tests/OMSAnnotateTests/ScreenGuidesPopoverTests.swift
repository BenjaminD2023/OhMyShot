import AppKit
import Foundation
import OMSCore
import SwiftUI
import Testing
@testable import OMSAnnotate

@MainActor
private struct LiveLayoutPopoverFixture {
    let visibleFrame: CGRect
    let popoverWindow: NSWindow
    let hostingView: NSView
    let toolbar: GuidesToolbar
    let model: LayoutPopoverModel

    static func withPopover(defaults: UserDefaults, _ run: (Self) async throws -> Void) async throws {
        let visibleFrame = try #require(NSScreen.screens.first).visibleFrame
        let (anchorWindow, anchor) = makeAnchor(visibleFrame: visibleFrame)
        defer { anchorWindow.close() }
        let controller = ScreenGuidesController(defaults: defaults)
        defer { controller.stop() }
        controller.updateLayout(configuration(for: .columns))

        var content: (LayoutPopoverModel, NSView)?
        let toolbar = GuidesToolbar(controller: controller) { model in
            let host = NSHostingController(rootView: ScreenGuidesLayoutPopoverView(model: model).environment(\.accessibilityEnabled, true))
            content = (model, host.view)
            return host
        }
        defer { toolbar.dismissPopover(); toolbar.close() }
        let bar = try #require(toolbar.contentView as? GuidesToolbarView)
        bar.onOpenLayoutPopover?(anchor)
        let (model, view) = try #require(content)
        let window = try #require(view.window)
        let fixture = Self(visibleFrame: visibleFrame, popoverWindow: window, hostingView: view, toolbar: toolbar, model: model)
        await fixture.settleLayout()
        try await run(fixture)
    }

    private func settleLayout() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        hostingView.layoutSubtreeIfNeeded()
    }

    func selectMode(_ kind: LayoutOverlayConfig.Kind, labeled label: String) async throws {
        let picker = try #require(modePicker(in: hostingView))
        let index = try #require((0..<picker.segmentCount).first { picker.label(forSegment: $0) == label })
        picker.selectedSegment = index
        try #require(picker.sendAction(picker.action, to: picker.target))
        await settleLayout()
        #expect(model.config.kind == kind)
        #expect(model.config.isEnabled)
    }

    private func modePicker(in view: NSView) -> NSSegmentedControl? {
        if let picker = view as? NSSegmentedControl { return picker }
        return view.subviews.lazy.compactMap(modePicker(in:)).first
    }

    func toggleOverlay() async throws {
        let wasEnabled = model.config.isEnabled
        try await press(label: String(localized: "Show Layout Overlay", bundle: .module), role: .checkBox)
        #expect(model.config.isEnabled != wasEnabled)
    }

    func apply(_ preset: LayoutPreset) async throws {
        let expected = preset.apply(preservingColor: model.config.color, opacity: model.config.opacity)
        try await press(label: preset.title, role: .button)
        #expect(model.config == expected)
    }

    func expectVisibleControls() throws {
        #expect(toolbar.isPopoverShown && popoverWindow.isVisible)
        #expect(hostingView.window === popoverWindow)
        #expect(visibleFrame.contains(popoverWindow.frame))
        let visibleContent = hostingView.visibleRect.intersection(hostingView.bounds)
        let viewport = popoverWindow.convertToScreen(hostingView.convert(visibleContent, to: nil))
        let elements = accessibilityElements()
        let controls: [(String, NSAccessibility.Role)] = [
            (String(localized: "Layout Overlay", bundle: .module), .staticText),
            (String(localized: "Presets", bundle: .module), .staticText),
            (String(localized: "Show Layout Overlay", bundle: .module), .checkBox),
        ] + LayoutPreset.allCases.map { ($0.title, .button) }
        for (label, role) in controls {
            let item = try element(in: elements, labeled: label, role: role)
            let frame = try #require(item.accessibilityFrame?())
            #expect(!frame.isEmpty && viewport.contains(frame), "\(label): \(frame) outside \(viewport)")
            if role != .staticText {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                let hit = hostingView.accessibilityHitTest(center) as AnyObject?
                #expect(hit?.accessibilityLabel?() == label, "Hit testing \(label) at \(center)")
            }
        }
    }

    private func press(label: String, role: NSAccessibility.Role) async throws {
        let item = try element(in: accessibilityElements(), labeled: label, role: role)
        try #require(item.accessibilityPerformPress?() == true, "Cannot press \(label)")
        await settleLayout()
    }

    private func element(in elements: [AnyObject], labeled label: String, role: NSAccessibility.Role) throws -> AnyObject {
        let matches = elements.filter { item in
            guard item.accessibilityRole?() == role else { return false }
            if item.accessibilityLabel?() == label { return true }
            guard role == .staticText else { return false }
            let text: String? = item.accessibilityValue?()
            return text == label
        }
        try #require(matches.count == 1, "Expected one \(role.rawValue) named \(label), found \(matches.count)")
        return try #require(matches.first)
    }

    private func accessibilityElements() -> [AnyObject] {
        var pending: [AnyObject] = [hostingView]
        var visited = Set<ObjectIdentifier>()
        var elements: [AnyObject] = []
        while let element = pending.popLast() {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            elements.append(element)
            pending.append(contentsOf: (element.accessibilityChildren?() ?? []).map { $0 as AnyObject })
        }
        return elements
    }

    fileprivate static func configuration(for kind: LayoutOverlayConfig.Kind) -> LayoutOverlayConfig {
        LayoutOverlayConfig(
            isEnabled: true,
            kind: kind,
            columnCount: 4,
            columnGutter: 16,
            columnMargin: 16,
            maxContainerWidth: 1440,
            rowCount: 0,
            respectsSafeArea: true
        )
    }

    fileprivate static func makeAnchor(visibleFrame: CGRect) -> (NSPanel, NSView) {
        let window = NSPanel(
            contentRect: CGRect(x: visibleFrame.midX - 160, y: visibleFrame.maxY - 54, width: 320, height: 54),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .statusBar

        let anchor = NSView(frame: CGRect(x: 145, y: 12, width: 30, height: 30))
        let contentView = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
        contentView.addSubview(anchor)
        window.contentView = contentView
        window.orderFrontRegardless()
        window.displayIfNeeded()
        return (window, anchor)
    }
}

@MainActor
struct ScreenGuidesPopoverTests {
    private let defaults = ScratchDefaults()

    @Test func layoutPopoverUsesVisibleSpaceAndGuideCanvasSitsBelowModalPanels() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let toolbarAtTop = CGRect(x: 700, y: 840, width: 30, height: 30)
        let toolbarAtBottom = CGRect(x: 700, y: 30, width: 30, height: 30)

        #expect(GuidesLayoutPopoverPlacement.preferredEdge(anchorFrame: toolbarAtTop, visibleFrame: visibleFrame) == .minY)
        #expect(GuidesLayoutPopoverPlacement.preferredEdge(anchorFrame: toolbarAtBottom, visibleFrame: visibleFrame) == .maxY)
        #expect(GuidesPanel.level.rawValue > NSWindow.Level.normal.rawValue)
        #expect(GuidesPanel.level.rawValue < NSWindow.Level.modalPanel.rawValue)
    }

    @Test func layoutPopoverFitsVisibleScreenAtTopForColumnsAndBothModes() throws {
        let screen = try #require(NSScreen.screens.first)
        let visibleFrame = screen.visibleFrame
        let (anchorWindow, anchor) = LiveLayoutPopoverFixture.makeAnchor(visibleFrame: visibleFrame)
        defer { anchorWindow.close() }
        let anchorScreenFrame = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let spaceBelowAnchor = anchorScreenFrame.minY - visibleFrame.minY
        let spaceAboveAnchor = visibleFrame.maxY - anchorScreenFrame.maxY
        #expect(anchorScreenFrame.minY > visibleFrame.midY)
        #expect(anchorScreenFrame.maxY <= visibleFrame.maxY)
        #expect(spaceBelowAnchor > spaceAboveAnchor)

        for kind in [LayoutOverlayConfig.Kind.columns, .columnsAndGrid] {
            let config = LiveLayoutPopoverFixture.configuration(for: kind)
            let hosting = NSHostingController(rootView: ScreenGuidesLayoutPopoverView(model: LayoutPopoverModel(config: config)))
            hosting.view.layoutSubtreeIfNeeded()
            let requiredContentSize = hosting.view.fittingSize
            #expect(requiredContentSize.width > 0 && requiredContentSize.height > 0)
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = false
            popover.contentViewController = hosting
            GuidesLayoutPopoverPlacement.show(popover, relativeTo: anchor)
            defer { popover.close() }

            let popoverWindow = try #require(hosting.view.window)
            let frame = popoverWindow.frame
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.minX >= visibleFrame.minX)
            #expect(frame.maxX <= visibleFrame.maxX)
            #expect(frame.minY >= visibleFrame.minY)
            #expect(frame.maxY <= visibleFrame.maxY)
            #expect(hosting.view.frame.width >= requiredContentSize.width - 1)
            #expect(hosting.view.frame.height >= requiredContentSize.height - 1)
        }
    }

    @Test func openLayoutPopoverResizesInPlaceAcrossColumnsAndBoth() async throws {
        try await LiveLayoutPopoverFixture.withPopover(defaults: defaults.make()) { fixture in
            try fixture.expectVisibleControls()
            let columnsHeight = fixture.popoverWindow.frame.height
            try await fixture.selectMode(.columnsAndGrid, labeled: String(localized: "Both", bundle: .module))
            try fixture.expectVisibleControls()
            #expect(fixture.popoverWindow.frame.height > columnsHeight)
            try await fixture.selectMode(.columns, labeled: String(localized: "Columns", bundle: .module))
            try fixture.expectVisibleControls()
            #expect(abs(fixture.popoverWindow.frame.height - columnsHeight) <= 1)

            for _ in 0..<2 {
                try await fixture.toggleOverlay()
                try fixture.expectVisibleControls()
            }
            for preset in LayoutPreset.allCases {
                try await fixture.apply(preset)
                try fixture.expectVisibleControls()
                #expect(fixture.model.activePreset == preset)
            }
        }
    }

    @Test func activePresetTracksMatchingConfigAndIgnoresColorAndOpacity() {
        let model = LayoutPopoverModel(config: LayoutPreset.columns12Web1280.apply(preservingColor: .red, opacity: 0.16))
        #expect(model.activePreset == .columns12Web1280)

        model.update { $0.color = .blue; $0.opacity = 0.42 }
        #expect(model.activePreset == .columns12Web1280)

        model.update { $0.columnGutter = 12 }
        #expect(model.activePreset == nil)

        model.apply(.grid8pt)
        #expect(model.activePreset == .grid8pt)

        model.update { $0.isEnabled = false }
        #expect(model.activePreset == nil)
    }

    @Test func modeSegmentedControlSpansFullPopoverWidthAcrossLocales() throws {
        let visibleFrame = try #require(NSScreen.screens.first).visibleFrame
        let (anchorWindow, anchor) = LiveLayoutPopoverFixture.makeAnchor(visibleFrame: visibleFrame)
        defer { anchorWindow.close() }

        for identifier in ["en", "zh-Hans", "fr", "es"] {
            let model = LayoutPopoverModel(config: LiveLayoutPopoverFixture.configuration(for: .columns))
            let hosting = NSHostingController(
                rootView: ScreenGuidesLayoutPopoverView(model: model)
                    .environment(\.locale, Locale(identifier: identifier))
            )
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = false
            popover.contentViewController = hosting
            GuidesLayoutPopoverPlacement.show(popover, relativeTo: anchor, model: model)
            defer { popover.close() }
            hosting.view.layoutSubtreeIfNeeded()

            func findSegmented(in view: NSView) -> NSSegmentedControl? {
                if let control = view as? NSSegmentedControl { return control }
                return view.subviews.lazy.compactMap(findSegmented(in:)).first
            }
            let picker = try #require(findSegmented(in: hosting.view))
            #expect(picker.segmentDistribution == .fillProportionally)
            // Content width is 336 - 32 = 304 pt; ensure short locales like zh-Hans still span edge-to-edge.
            #expect(picker.frame.width >= 296, "Locale \(identifier) segmented width was \(picker.frame.width)")
        }
    }

    @Test func layoutOptionsChipHighlightsWhilePopoverIsOpenAndAvailableHeightTracksSpace() throws {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let midAnchor = CGRect(x: 700, y: 440, width: 30, height: 30)
        #expect(GuidesLayoutPopoverPlacement.availableHeight(anchorFrame: midAnchor, visibleFrame: visibleFrame) == 412)

        let screen = try #require(NSScreen.screens.first)
        let (anchorWindow, anchor) = LiveLayoutPopoverFixture.makeAnchor(visibleFrame: screen.visibleFrame)
        defer { anchorWindow.close() }
        let controller = ScreenGuidesController(defaults: defaults.make())
        defer { controller.stop() }
        let toolbar = GuidesToolbar(controller: controller)
        defer { toolbar.dismissPopover(); toolbar.close() }
        let bar = try #require(toolbar.contentView as? GuidesToolbarView)

        #expect(!bar.isLayoutPopoverShown)
        bar.onOpenLayoutPopover?(anchor)
        #expect(toolbar.isPopoverShown && bar.isLayoutPopoverShown)
        toolbar.dismissPopover()
        #expect(!toolbar.isPopoverShown && !bar.isLayoutPopoverShown)
    }
}
