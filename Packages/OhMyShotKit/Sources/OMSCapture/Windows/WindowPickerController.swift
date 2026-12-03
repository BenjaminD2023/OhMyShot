import AppKit
import OMSCore
import OMSDesign
import UniformTypeIdentifiers

/// One app, one preview, one capture action. Other windows stay inside their app's switcher instead of
/// becoming a flat inventory. The panel takes key focus without activating us or moving the target.
final class WindowPickerController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    var onChoose: ((WindowTarget, RecordingChoices?, NSEvent.ModifierFlags) -> Void)?
    var previewSnapshot: ((WindowTarget) async throws -> WindowSnapshot)?
    var onPreviewReset: (() -> Void)?
    var refreshWindowList: (() async throws -> [WindowCatalog.Choice])?
    private(set) var confirmedSnapshot: WindowSnapshot?
    var onCancel: (() -> Void)?
    var onBack: (() -> Void)?
    var onSelectOnScreen: (() -> Void)? {
        didSet { selectOnScreen.isHidden = onSelectOnScreen == nil }
    }
    var onRecordingChange: ((WindowTarget, RecordingChoices) -> Void)?
    var onCameraCommand: ((CameraBubbleCommand) -> Void)?
    var cameraFills: () -> Bool = { false }

    private let layout: DisplayLayout
    private let preferredProcessID: pid_t?
    private let load: () async throws -> [WindowCatalog.Choice]
    private let preview: (WindowTarget) async throws -> CGImage
    private let root = WindowPickerContent()
    private let apps = NSStackView()
    private let appScroll = NSScrollView()
    private let search = NSSearchField()
    private let searchButton = HoverTagButton()
    private let picture = NSImageView()
    private let previewSurface = WindowPreviewSurface()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let retry = NSButton(title: String(localized: "Try Again", bundle: .module), target: nil, action: nil)
    private let windowTitle = WindowTitleLabel(labelWithString: "")
    private let windowSwitch = NSPopUpButton()
    private let capture = NSButton(title: String(localized: "Capture", bundle: .module), target: nil, action: nil)
    private let selectOnScreen = HoverTagButton(title: String(localized: "Select on Screen", bundle: .module), target: nil, action: nil)
    private let back: NSButton
    private let recordingBar: RecordingBar?
    private var barWidth: NSLayoutConstraint?
    private var appScrollHeight: NSLayoutConstraint?
    private var choices: RecordingChoices?
    private(set) var model = WindowPickerModel()
    private var loading: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var generation = 0
    private var previewGeneration = 0
    private var isLoading = false
    private var previewReady = false
    private var listFailed = false
    private var hasClosed = false
    private var appButtons: [pid_t: WindowAppButton] = [:]
    private var menuLevel: NSWindow.Level?
    private var displayOptions: (any NSObjectProtocol)?
    private static let appRowHeight: CGFloat = WindowAppButton.size.height + 4

    init(
        layout: DisplayLayout, recording: RecordingChoices?, preferredProcessID: pid_t? = nil, offersBack: Bool = false,
        load: @escaping () async throws -> [WindowCatalog.Choice], preview: @escaping (WindowTarget) async throws -> CGImage
    ) {
        self.layout = layout
        self.preferredProcessID = preferredProcessID
        self.load = load
        self.preview = preview
        choices = recording
        recordingBar = recording.map { RecordingBar(choices: $0, recordsWindow: true, compact: true) }
        back = NSButton(title: offersBack ? String(localized: "Back", bundle: .module) : String(localized: "Cancel", bundle: .module), target: nil, action: nil)
        // The title sits on the content's own background: no separate title bar band above the preview.
        let panel = WindowPickerPanel(
            contentRect: CGRect(x: 0, y: 0, width: 620, height: 480),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.titlebarAppearsTransparent = true
        panel.title = recording == nil ? String(localized: "Capture Window", bundle: .module) : String(localized: "Record Window", bundle: .module)
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = root
        super.init(window: panel)
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.goBack() }
        panel.onSearch = { [weak self] in self?.showSearch() }
        panel.onRefresh = { [weak self] in self?.reload() }
        root.onConfirm = { [weak self] modifiers in self?.choose(modifiers: modifiers) }
        root.onMove = { [weak self] step in self?.moveApplication(by: step) }
        root.onMoveWindow = { [weak self] step in self?.moveWindow(by: step) }
        root.onSelectOnScreen = { [weak self] in self?.onSelectOnScreen?() }
        // The well and the tiles draw themselves, so Increase Contrast reaches them only when they are drawn again.
        displayOptions = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.previewSurface.needsDisplay = true
                for button in self.appButtons.values { button.needsDisplay = true }
            }
        }
        buildContent(offersBack: offersBack)
        configureRecordingBar()
        showStatus(String(localized: "Loading windows…", bundle: .module), busy: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(on display: DisplayInfo) {
        guard let window else { return }
        window.setFrameOrigin(CGPoint(x: display.frame.midX - window.frame.width / 2, y: display.frame.midY - window.frame.height / 2))
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(root)
        reload()
    }

    override func close() {
        hasClosed = true
        generation += 1
        previewGeneration += 1
        loading?.cancel()
        previewTask?.cancel()
        loading = nil
        previewTask = nil
        recordingBar?.stopLevelMonitoring()
        confirmedSnapshot = nil
        picture.image = nil
        onPreviewReset?()
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        displayOptions = nil
        super.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { onCancel?(); return false }

    private func buildContent(offersBack: Bool) {
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 4),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        search.placeholderString = String(localized: "Find an app or window", bundle: .module)
        search.setAccessibilityLabel(search.placeholderString)
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.isHidden = true
        search.heightAnchor.constraint(equalToConstant: 24).isActive = true

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setAccessibilityLabel(String(localized: "Window preview", bundle: .module))
        previewSurface.addSubview(picture)
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: previewSurface.leadingAnchor, constant: 12),
            picture.trailingAnchor.constraint(equalTo: previewSurface.trailingAnchor, constant: -12),
            picture.topAnchor.constraint(equalTo: previewSurface.topAnchor, constant: 12),
            picture.bottomAnchor.constraint(equalTo: previewSurface.bottomAnchor, constant: -12),
            previewSurface.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ])
        // Below the window's own size priority: the preview takes whatever height the rows around it leave.
        let previewHeight = previewSurface.heightAnchor.constraint(equalToConstant: 300)
        previewHeight.priority = .dragThatCannotResizeWindow
        previewHeight.isActive = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.alignment = .center
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 13)
        status.maximumNumberOfLines = 3
        retry.bezelStyle = .rounded
        retry.target = self
        retry.action = #selector(retryClicked(_:))
        let placeholder = NSStackView(views: [spinner, status, retry])
        placeholder.orientation = .vertical
        placeholder.spacing = 10
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        previewSurface.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: previewSurface.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: previewSurface.centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: previewSurface.widthAnchor, constant: -72),
        ])

        let caption = NSView()
        windowTitle.lineBreakMode = .byTruncatingTail
        windowTitle.font = .systemFont(ofSize: 13, weight: .medium)
        windowTitle.textColor = .labelColor
        windowTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // A borderless switcher as wide as its window's name, not a full-width field.
        windowSwitch.isBordered = false
        windowSwitch.font = .systemFont(ofSize: 13, weight: .medium)
        (windowSwitch.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        windowSwitch.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        windowSwitch.target = self
        windowSwitch.action = #selector(windowChosen(_:))
        windowSwitch.setAccessibilityLabel(String(localized: "Window", bundle: .module))
        windowSwitch.menu?.delegate = self
        searchButton.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: String(localized: "Find an app or window", bundle: .module))
        searchButton.isBordered = false
        // A symbol alone: its help comes as a hover tag, since the system's tooltip does not show over this panel.
        searchButton.imagePosition = .imageOnly
        searchButton.hoverTagGap = 6
        searchButton.contentTintColor = .secondaryLabelColor
        searchButton.target = self
        searchButton.action = #selector(searchClicked(_:))
        searchButton.toolTip = String(localized: "Find an app or window", bundle: .module)
        for view in [windowTitle, windowSwitch, searchButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            caption.addSubview(view)
            view.centerYAnchor.constraint(equalTo: caption.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            caption.heightAnchor.constraint(equalToConstant: 26),
            searchButton.trailingAnchor.constraint(equalTo: caption.trailingAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 28),
            searchButton.heightAnchor.constraint(equalToConstant: 26),
            windowTitle.leadingAnchor.constraint(equalTo: caption.leadingAnchor, constant: 4),
            windowTitle.trailingAnchor.constraint(lessThanOrEqualTo: searchButton.leadingAnchor, constant: -12),
            windowSwitch.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            windowSwitch.trailingAnchor.constraint(lessThanOrEqualTo: searchButton.leadingAnchor, constant: -12),
        ])

        apps.orientation = .horizontal
        apps.spacing = 4
        apps.alignment = .centerY
        appScroll.documentView = apps
        appScroll.drawsBackground = false
        appScroll.hasHorizontalScroller = true
        appScroll.autohidesScrollers = true
        appScroll.scrollerStyle = .overlay
        // The full-size content view would otherwise push the tiles down by the title bar's height.
        appScroll.automaticallyAdjustsContentInsets = false
        appScroll.contentInsets = NSEdgeInsetsZero
        appScrollHeight = appScroll.heightAnchor.constraint(equalToConstant: Self.appRowHeight)
        appScrollHeight?.isActive = true
        appScroll.setAccessibilityLabel(String(localized: "Applications", bundle: .module))

        let footer = NSView()
        back.target = self
        back.action = #selector(backClicked(_:))
        back.bezelStyle = .rounded
        back.isHidden = recordingBar != nil && !offersBack
        selectOnScreen.target = self
        selectOnScreen.action = #selector(selectOnScreenClicked(_:))
        selectOnScreen.bezelStyle = .rounded
        selectOnScreen.isHidden = onSelectOnScreen == nil
        // Titled, yet its key comes in a hover tag too: the system's tooltip does not show over this panel.
        selectOnScreen.tagsTitle = true
        selectOnScreen.hoverTagGap = 6
        selectOnScreen.toolTip = String(localized: "Click a window directly on screen (Space)", bundle: .module)
        selectOnScreen.setAccessibilityHelp(selectOnScreen.toolTip)
        selectOnScreen.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (selectOnScreen.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        capture.target = self
        capture.action = #selector(captureClicked(_:))
        capture.bezelStyle = .rounded
        capture.keyEquivalent = "\r"
        capture.isHidden = recordingBar != nil
        if let recordingBar {
            let leadingActions = NSStackView(views: [back, selectOnScreen])
            leadingActions.orientation = .horizontal
            leadingActions.spacing = 8
            leadingActions.alignment = .centerY
            leadingActions.detachesHiddenViews = true
            leadingActions.translatesAutoresizingMaskIntoConstraints = false
            recordingBar.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(leadingActions)
            footer.addSubview(recordingBar)
            NSLayoutConstraint.activate([
                leadingActions.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
                leadingActions.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
                leadingActions.trailingAnchor.constraint(lessThanOrEqualTo: recordingBar.leadingAnchor, constant: -8),
                recordingBar.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
                recordingBar.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
                recordingBar.heightAnchor.constraint(equalToConstant: RecordingBar.height),
            ])
            barWidth = recordingBar.widthAnchor.constraint(equalToConstant: recordingBar.fittingSize.width)
            barWidth?.isActive = true
        } else {
            for view in [selectOnScreen, back, capture] {
                view.translatesAutoresizingMaskIntoConstraints = false
                footer.addSubview(view)
                view.centerYAnchor.constraint(equalTo: footer.centerYAnchor).isActive = true
            }
            // A dialog's buttons: subtle screen-select switch at leading; Cancel beside default Capture at trailing.
            NSLayoutConstraint.activate([
                selectOnScreen.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
                selectOnScreen.trailingAnchor.constraint(lessThanOrEqualTo: back.leadingAnchor, constant: -12),
                back.trailingAnchor.constraint(equalTo: capture.leadingAnchor, constant: -12),
                back.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
                capture.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
                capture.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            ])
        }
        footer.heightAnchor.constraint(equalToConstant: 42).isActive = true
        for view in [search, previewSurface, caption, appScroll, footer] {
            content.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        updateActions()
    }

    private func configureRecordingBar() {
        guard let bar = recordingBar else { return }
        bar.onOutput = { [weak self] output in self?.change { $0.output = output } }
        bar.onMicrophone = { [weak self] id in
            self?.change { $0.microphone = id != nil; if let id { $0.microphoneID = id } }
        }
        bar.onCamera = { [weak self] id in
            self?.change { $0.camera = id != nil; if let id { $0.cameraID = id } }
        }
        bar.onCameraStyle = { [weak self] style in
            self?.change { $0.cameraStyle = style }
        }
        bar.onCameraCommand = { [weak self] command in
            self?.onCameraCommand?(command)
        }
        bar.cameraFills = { [weak self] in
            self?.cameraFills() ?? false
        }
        bar.onToggle = { [weak self] toggle in
            self?.change {
                switch toggle {
                case .systemAudio: $0.systemAudio.toggle()
                case .microphone: $0.microphone.toggle()
                case .clicks: $0.showsClicks.toggle()
                case .keystrokes: $0.showsKeystrokes.toggle()
                case .camera: $0.camera.toggle()
                }
            }
        }
        bar.onRecord = { [weak self] in self?.choose() }
        bar.onCancel = { [weak self] in self?.onCancel?() }
    }

    private func change(_ update: (inout RecordingChoices) -> Void) {
        guard var choices else { return }
        update(&choices)
        self.choices = choices
        recordingBar?.update(choices)
        barWidth?.constant = recordingBar?.fittingSize.width ?? 0
        if let selected = model.selected { onRecordingChange?(selected.target, choices) }
    }

    @discardableResult
    func reload() -> Task<Void, Never> {
        loading?.cancel()
        previewTask?.cancel()
        let refreshing = generation > 0
        generation += 1
        let generation = generation
        isLoading = true
        listFailed = false
        previewReady = false
        confirmedSnapshot = nil
        picture.image = nil
        onPreviewReset?()
        showStatus(String(localized: "Loading windows…", bundle: .module), busy: true)
        updateActions()
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let fetched: [WindowCatalog.Choice]
                if refreshing, let refreshWindowList { fetched = try await refreshWindowList() }
                else { fetched = try await load() }
                guard !hasClosed, !Task.isCancelled, generation == self.generation else { return }
                if let panel = window as? WindowPickerPanel {
                    let highest = fetched.lazy.filter { $0.isOnScreen && !$0.target.isOnScreenPopup }.map(\.layer).max() ?? 0
                    panel.minimumLevel = NSWindow.Level(rawValue: min(highest, Int(CGWindowLevelForKey(.maximumWindow)) - 1) + 1)
                    panel.level = OverlayPanel.annotationLevel
                }
                let eligible = recordingBar == nil ? fetched : fetched.filter { !$0.target.isOnScreenPopup }
                model.replace(eligible, preferredProcessID: preferredProcessID)
            } catch {
                guard !hasClosed, !Task.isCancelled, generation == self.generation else { return }
                model.replace([], preferredProcessID: nil)
                listFailed = true
            }
            isLoading = false
            rebuildApps()
            await selectCurrent().value
        }
        loading = task
        return task
    }

    private func rebuildApps() {
        for view in apps.arrangedSubviews { apps.removeArrangedSubview(view); view.removeFromSuperview() }
        appButtons = [:]
        for application in model.applications {
            let button = WindowAppButton(name: application.name, processID: application.processID)
            button.target = self
            button.action = #selector(appChosen(_:))
            button.tag = Int(application.processID)
            apps.addArrangedSubview(button)
            appButtons[application.processID] = button
        }
        // An always-shown scroller takes its height from the clip view; the row grows by it instead of cutting the tiles.
        root.layoutSubtreeIfNeeded()
        let overflows = apps.fittingSize.width > appScroll.frame.width
        appScrollHeight?.constant = Self.appRowHeight
            + (overflows && appScroll.scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
        apps.frame = CGRect(origin: .zero, size: CGSize(width: max(appScroll.frame.width, apps.fittingSize.width), height: Self.appRowHeight))
    }

    @discardableResult
    private func selectCurrent() -> Task<Void, Never> {
        previewTask?.cancel()
        previewGeneration += 1
        let revision = previewGeneration
        previewReady = false
        confirmedSnapshot = nil
        picture.image = nil
        onPreviewReset?()
        for (pid, button) in appButtons { button.selected = pid == model.selectedProcessID }
        windowSwitch.removeAllItems()
        for item in model.application?.windows ?? [] {
            let menuItem = NSMenuItem(title: title(of: item.target), action: nil, keyEquivalent: "")
            menuItem.representedObject = item.target.id
            windowSwitch.menu?.addItem(menuItem)
        }
        if let index = model.application?.windows.firstIndex(where: { $0.target.id == model.selectedWindowID }) { windowSwitch.selectItem(at: index) }
        windowSwitch.isHidden = (model.application?.windows.count ?? 0) <= 1
        windowTitle.isHidden = !windowSwitch.isHidden
        windowTitle.stringValue = model.selected.map { title(of: $0.target) } ?? ""
        windowTitle.help = model.selected.map { "\($0.target.ownerName) — \(title(of: $0.target))\n\($0.target.display(in: layout)?.name ?? "")" }
        updateActions()
        guard let selected = model.selected, !isLoading else {
            let message = listFailed ? String(localized: "Couldn’t load windows. Try again.", bundle: .module)
                : model.query.isEmpty ? String(localized: "Open an app to capture its window.", bundle: .module)
                : String(localized: "No matching apps or windows.", bundle: .module)
            showStatus(message, busy: isLoading, canRetry: model.query.isEmpty)
            return Task {}
        }
        if let choices { onRecordingChange?(selected.target, choices) }
        showStatus(String(localized: "Loading preview…", bundle: .module), busy: true)
        appButtons[selected.processID]?.scrollToVisible(appButtons[selected.processID]?.bounds ?? .zero)
        let target = selected.target
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await previewSnapshot?(target)
                let image: CGImage
                if let snapshot { image = snapshot.frame.image } else { image = try await preview(target) }
                guard !hasClosed, !Task.isCancelled, revision == previewGeneration, model.selectedWindowID == target.id else { return }
                confirmedSnapshot = snapshot
                picture.image = NSImage(cgImage: image, size: .zero)
                picture.setAccessibilityValue(title(of: target))
                previewReady = true
                showStatus(nil)
            } catch {
                guard !hasClosed, !Task.isCancelled, revision == previewGeneration else { return }
                let message = (error as? WindowSnapshotStore.StoreError) == .budgetExceeded
                    ? String(localized: "This window is too large to capture. Resize it or choose a smaller window.", bundle: .module)
                    : String(localized: "This window is not available. Try another window or refresh.", bundle: .module)
                showStatus(message, canRetry: true)
            }
            updateActions()
        }
        previewTask = task
        return task
    }

    private func title(of target: WindowTarget) -> String {
        let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? target.ownerName : title
    }

    private func updateActions() {
        let enabled = !isLoading && previewReady && model.selected != nil
        capture.isEnabled = enabled
        recordingBar?.canRecord = enabled
        windowSwitch.isEnabled = !isLoading
        for button in appButtons.values { button.isEnabled = !isLoading }
    }

    private func showStatus(_ message: String?, busy: Bool = false, canRetry: Bool = false) {
        status.stringValue = message ?? ""
        status.isHidden = message == nil
        retry.isHidden = !canRetry
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
    }

    private static func currentModifiers() -> NSEvent.ModifierFlags {
        if let event = NSApp?.currentEvent, event.type == .leftMouseUp || event.type == .keyDown {
            return event.modifierFlags
        }
        return NSEvent.modifierFlags
    }

    private func choose(modifiers: NSEvent.ModifierFlags = WindowPickerController.currentModifiers()) {
        guard !isLoading, previewReady, let selected = model.selected else { return }
        recordingBar?.stopLevelMonitoring()
        onChoose?(selected.target, choices, modifiers)
    }

    private func goBack() {
        if !search.isHidden {
            search.stringValue = ""
            search.isHidden = true
            model.filter("")
            rebuildApps()
            selectCurrent()
            window?.makeFirstResponder(root)
        } else if let onBack { onBack() } else { onCancel?() }
    }

    private func showSearch() {
        search.isHidden = false
        root.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(search)
    }

    private func moveApplication(by step: Int) {
        guard !isLoading else { return }
        model.moveApplication(by: step)
        selectCurrent()
        announceSelection()
    }

    /// Up and Down go through the chosen app's windows, as its switcher does for the pointer.
    private func moveWindow(by step: Int) {
        guard !isLoading, (model.application?.windows.count ?? 0) > 1 else { return }
        model.moveWindow(by: step)
        selectCurrent()
        announceSelection()
    }

    /// The content view keeps the keys, so no control's own change tells VoiceOver what the arrow keys chose.
    private func announceSelection() {
        guard let selected = model.selected else { return }
        let name = title(of: selected.target)
        VoiceOver.announce(name == selected.target.ownerName ? name : "\(selected.target.ownerName), \(name)", from: window)
    }

    @objc private func appChosen(_ sender: NSButton) {
        guard !isLoading else { return }
        model.selectApplication(pid_t(sender.tag))
        selectCurrent()
        window?.makeFirstResponder(root)
    }
    @objc private func windowChosen(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? UInt32 else { return }
        model.selectWindow(id)
        selectCurrent()
        window?.makeFirstResponder(root)
    }
    @objc private func retryClicked(_ sender: Any?) { reload() }
    @objc private func searchClicked(_ sender: Any?) { showSearch() }
    @objc private func captureClicked(_ sender: Any?) { choose() }
    @objc private func selectOnScreenClicked(_ sender: Any?) { onSelectOnScreen?() }
    @objc private func backClicked(_ sender: Any?) { goBack() }

    func controlTextDidChange(_ obj: Notification) {
        model.filter(search.stringValue)
        rebuildApps()
        selectCurrent()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.moveDown(_:)) { window?.makeFirstResponder(root); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { choose(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { goBack(); return true }
        return false
    }
    func menuWillOpen(_ menu: NSMenu) {
        menuLevel = window?.level
        window?.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
    }
    func menuDidClose(_ menu: NSMenu) {
        if let menuLevel { window?.level = menuLevel }
        menuLevel = nil
    }
}

private final class WindowPickerPanel: NSPanel {
    var minimumLevel = NSWindow.Level.normal
    override var level: NSWindow.Level {
        get { super.level }
        set { super.level = max(minimumLevel, newValue) }
    }
    var onCancel: (() -> Void)?
    var onSearch: (() -> Void)?
    var onRefresh: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "f" { onSearch?(); return true }
            if key == "r" { onRefresh?(); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class WindowPickerContent: NSView {
    var onConfirm: ((NSEvent.ModifierFlags) -> Void)?
    var onMove: ((Int) -> Void)?
    var onMoveWindow: ((Int) -> Void)?
    var onSelectOnScreen: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) { NSColor.windowBackgroundColor.setFill(); dirtyRect.fill() }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onConfirm?(event.modifierFlags)
        case 49: onSelectOnScreen?()
        case 123: onMove?(-1)
        case 124: onMove?(1)
        case 126: onMoveWindow?(-1)
        case 125: onMoveWindow?(1)
        case 53: window?.cancelOperation(nil)
        default: super.keyDown(with: event)
        }
    }
}

/// A quiet well the window's picture sits in: the chip hover fill with a card's hairline.
private final class WindowPreviewSurface: NSView {
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark, contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let width = Theme.Material.edgeWidth(contrast: contrast)
        let path = CGPath.continuousRoundedRect(bounds.insetBy(dx: width / 2, dy: width / 2), radius: Theme.Radius.card)
        context.addPath(path)
        context.setFillColor(Theme.ChipFill.hoverColor(dark: dark, contrast: contrast))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(Theme.Material.edge(dark: dark, contrast: contrast))
        context.setLineWidth(width)
        context.strokePath()
    }
}

/// The chosen window's title. The pointer resting on it reads it whole, with its app and its display, in a hover tag:
/// the system's tooltip does not show over this panel.
private final class WindowTitleLabel: NSTextField {
    var help: String? {
        didSet {
            setAccessibilityHelp(help)
            if help != oldValue { HoverTag.shared.withdraw(from: self) }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
        if let help, !help.isEmpty { HoverTag.shared.schedule(help, for: self, gap: 6) }
    }
    override func mouseExited(with event: NSEvent) {
        HoverTag.shared.withdraw(from: self)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        HoverTag.shared.withdraw(from: self)
    }
    override func viewDidHide() {
        super.viewDidHide()
        HoverTag.shared.withdraw(from: self)
    }
}

/// An app's tile: its icon over its name, filled like every other chip under the pointer and when chosen.
private final class WindowAppButton: NSButton {
    static let size = NSSize(width: 78, height: 72)
    private static let iconSide: CGFloat = 36
    private static let cornerRadius: CGFloat = 10
    private static let labelInset: CGFloat = 6
    var selected = false { didSet { state = selected ? .on : .off; needsDisplay = true } }
    private let icon: NSImage
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(name: String, processID: pid_t) {
        icon = NSRunningApplication(processIdentifier: processID)?.icon ?? NSWorkspace.shared.icon(for: .application)
        super.init(frame: .zero)
        title = name
        isBordered = false
        setButtonType(.onOff)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        // A name cut short is read whole in a hover tag: the system's tooltip does not show over this panel.
        if label.size().width > bounds.width - Self.labelInset * 2 { HoverTag.shared.schedule(title, for: self, gap: 6) }
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        HoverTag.shared.withdraw(from: self)
    }
    override func mouseDown(with event: NSEvent) {
        HoverTag.shared.withdraw(from: self)
        super.mouseDown(with: event)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        HoverTag.shared.withdraw(from: self)
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // Reached with Tab when Full Keyboard Access is on; the ring follows the tile's own shape.
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(.continuousRoundedRect(bounds, radius: Self.cornerRadius))
        context.fillPath()
    }

    private var label: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let color: NSColor = selected ? .labelColor : .secondaryLabelColor
        return NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: selected ? .semibold : .regular),
            .foregroundColor: color.withAlphaComponent(color.alphaComponent * (isEnabled ? 1 : 0.5)),
            .paragraphStyle: paragraph,
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark, contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let fill = selected || isHighlighted ? Theme.ChipFill.selected(dark: dark, contrast: contrast)
            : hovering && isEnabled ? Theme.ChipFill.hover(dark: dark, contrast: contrast) : 0
        if fill > 0, let context = NSGraphicsContext.current?.cgContext {
            context.addPath(.continuousRoundedRect(bounds, radius: Self.cornerRadius))
            context.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: fill))
            context.fillPath()
        }
        let fraction: CGFloat = isEnabled ? 1 : 0.5
        // Top-down positions, whichever way this view is flipped.
        func rect(top: CGFloat, height: CGFloat, inset: CGFloat) -> NSRect {
            NSRect(x: inset, y: isFlipped ? top : bounds.height - top - height, width: bounds.width - inset * 2, height: height)
        }
        let side = Self.iconSide
        icon.draw(in: NSRect(x: (bounds.width - side) / 2, y: rect(top: 8, height: side, inset: 0).minY, width: side, height: side),
                   from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        label.draw(with: rect(top: 8 + side + 6, height: 15, inset: Self.labelInset), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
