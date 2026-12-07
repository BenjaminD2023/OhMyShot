import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// The menu bar icon and its menu.
extension CompositionRoot {
    /// The menu bar icon and its menu: the captures, the tools, the pictures to open or pin, the history, and the app.
    func makeStatusItem() -> StatusItemController {
        // In the Pins menu, and a tile in the launcher.
        let togglePins = StatusItemController.Entry(
            title: String(localized: "Hide Pins"),
            systemImage: "pin.slash",
            currentSystemImage: { [weak self] in self?.pins.areHidden == true ? "pin" : "pin.slash" },
            shortcut: .togglePins,
            isEnabled: { [weak self] in !(self?.pins.isEmpty ?? true) },
            currentTitle: { [weak self] in self?.pins.areHidden == true ? String(localized: "Show Pins") : String(localized: "Hide Pins") }
        ) { [weak self] in
            self?.handle(.togglePins, from: .menu)
        }
        let captureEntries: [StatusItemController.Entry] = [
            .init(title: String(localized: "All-In-One"), systemImage: "camera.viewfinder", shortcut: .allInOne) { [weak self] in self?.handle(.allInOne, from: .menu) },
            .init(title: String(localized: "Capture Area"), systemImage: "rectangle.dashed", shortcut: .captureArea) { [weak self] in self?.handle(.captureArea, from: .menu) },
            .init(title: String(localized: "Annotate Area"), systemImage: "pencil.and.scribble", shortcut: .annotateArea) { [weak self] in self?.handle(.annotateArea, from: .menu) },
            .init(title: String(localized: "Capture Area and Pin"), systemImage: "pin", shortcut: .pinArea) { [weak self] in self?.handle(.pinArea, from: .menu) },
            // The rest of what an area can go straight to, out of the way of the ones used most.
            moreAreaCapturesEntry(),
            customShortcutsEntry(),
            .init(title: String(localized: "Capture Window"), systemImage: "macwindow", shortcut: .captureWindow) { [weak self] in self?.handle(.captureWindow, from: .menu) },
            .init(title: String(localized: "Capture Fullscreen"), systemImage: "display", shortcut: .captureFullscreen) { [weak self] in self?.handle(.captureFullscreen, from: .menu) },
            .init(
                title: String(localized: "Self-Timer"),
                systemImage: "timer",
                shortcut: .selfTimer,
                currentTitle: { [weak self] in
                    self?.captures.isSelfTimerRunning == true ? String(localized: "Cancel Self-Timer") : String(localized: "Self-Timer")
                },
                isActiveStatus: { [weak self] in self?.captures.isSelfTimerRunning == true }
            ) { [weak self] in
                self?.handle(.selfTimer, from: .menu)
            },
            .init(
                title: String(localized: "Scrolling Capture"),
                systemImage: "arrow.up.and.down.text.horizontal",
                shortcut: .scrollingCapture,
                currentTitle: { [weak self] in self?.scrolling.menuTitle ?? String(localized: "Scrolling Capture") },
                isActiveStatus: { [weak self] in self?.scrolling.isCapturing == true }
            ) { [weak self] in
                self?.handle(.scrollingCapture, from: .menu)
            },
            .init(
                title: String(localized: "Cancel Scrolling Capture"),
                systemImage: "xmark.circle",
                isHidden: { [weak self] in self?.scrolling.isCapturing != true }
            ) { [weak self] in
                self?.scrolling.cancel()
            },
            .init(
                title: String(localized: "Record Screen"),
                systemImage: "record.circle",
                shortcut: .recordScreen,
                currentTitle: { [weak self] in
                    guard let self else { return String(localized: "Record Screen") }
                    if recordings.isRecording { return String(localized: "Stop Recording") }
                    if recordings.isCountingDown { return String(localized: "Cancel Recording") }
                    return String(localized: "Record Screen")
                },
                isActiveStatus: { [weak self] in
                    self?.recordings.isRecording == true || self?.recordings.isCountingDown == true
                }
            ) { [weak self] in
                self?.handle(.recordScreen, from: .menu)
            },
            // While a Studio movie is exported after its window closed, it can be stopped from here.
            .init(
                title: String(localized: "Cancel Studio Export"),
                systemImage: "xmark.circle",
                isHidden: { [weak self] in self?.recordings.isExportingStudio != true }
            ) { [weak self] in
                self?.recordings.cancelStudioExports()
            },
        ]
        let textCaptureEntries: [StatusItemController.Entry] = [
            .init(title: String(localized: "Capture Text"), systemImage: "text.viewfinder", shortcut: .captureText) { [weak self] in self?.handle(.captureText, from: .menu) },
            .init(
                title: String(localized: "Capture Formula"), systemImage: "function", shortcut: .captureFormula,
                isHidden: { [weak self] in self?.readerPacks.formula == nil }
            ) { [weak self] in
                self?.handle(.captureFormula, from: .menu)
            },
            .init(title: String(localized: "Translate Area"), systemImage: "translate", shortcut: .translateArea) { [weak self] in self?.handle(.translateArea, from: .menu) },
        ]
        let toolEntries: [StatusItemController.Entry] = [
            .init(title: String(localized: "Pick Color"), systemImage: "eyedropper", shortcut: .pickColor) { [weak self] in self?.handle(.pickColor, from: .menu) },
            .init(title: String(localized: "Measure"), systemImage: "ruler", shortcut: .measure) { [weak self] in self?.handle(.measure, from: .menu) },
            .init(
                title: String(localized: "Draw on Screen"),
                // Its own symbol: `pencil.and.scribble` is Annotate's everywhere, and Annotate Area is a tile beside this one.
                systemImage: "hand.draw",
                shortcut: .drawOnScreen,
                currentTitle: { [weak self] in
                    self?.sketch.isActive == true ? String(localized: "Stop Drawing on Screen") : String(localized: "Draw on Screen")
                },
                isActiveStatus: { [weak self] in self?.sketch.isActive == true }
            ) { [weak self] in self?.handle(.drawOnScreen, from: .menu) },
            .init(
                title: String(localized: "Guides & Layout"),
                systemImage: "grid",
                shortcut: .screenGuides,
                currentTitle: { [weak self] in
                    self?.isGuidesActive == true ? String(localized: "Hide Guides & Layout") : String(localized: "Guides & Layout")
                },
                isActiveStatus: { [weak self] in self?.isGuidesActive == true }
            ) { [weak self] in self?.handle(.screenGuides, from: .menu) },
            .separator,
            .init(
                title: String(localized: "Hide Desktop Icons"),
                systemImage: "eye.slash",
                currentSystemImage: { [weak self] in self?.settings.hidesDesktopIcons == true ? "eye" : "eye.slash" },
                shortcut: .toggleDesktopIcons,
                currentTitle: { [weak self] in
                    self?.settings.hidesDesktopIcons == true ? String(localized: "Show Desktop Icons") : String(localized: "Hide Desktop Icons")
                }
            ) { [weak self] in
                self?.handle(.toggleDesktopIcons, from: .menu)
            },
        ]
        let imageEntries: [StatusItemController.Entry] = [
            // A picture already on disk or on the clipboard, to annotate, pin, or read.
            .init(title: String(localized: "Open Image"), systemImage: "photo") { [weak self] in
                [
                    .init(title: String(localized: "Annotate…"), perform: { [weak self] in
                        self?.usedFromMenu("openAnnotate")
                        self?.chooseFilesToAnnotate()
                    }),
                    .init(title: String(localized: "Pin…"), perform: { [weak self] in
                        self?.usedFromMenu("pinImage")
                        self?.choosePicturesToPin()
                    }),
                    .init(title: String(localized: "Recognize Text…"), perform: { [weak self] in
                        self?.usedFromMenu("captureText")
                        self?.textCapture.openImageFile()
                    }),
                ]
            },
            .init(title: String(localized: "From Clipboard"), systemImage: "list.clipboard") { [weak self] in
                [
                    .init(
                        title: String(localized: "Annotate"),
                        shortcut: .openFromClipboard,
                        isEnabled: { PasteboardImage.mayHoldImage(.general) }
                    ) { [weak self] in
                        self?.handle(.openFromClipboard, from: .menu)
                    },
                    .init(title: String(localized: "Pin"), shortcut: .pinFromClipboard, isEnabled: { Self.clipboardMayHoldPin() }) { [weak self] in
                        self?.handle(.pinFromClipboard, from: .menu)
                    },
                    .init(
                        title: String(localized: "Recognize Text"),
                        shortcut: .recognizeClipboard,
                        isEnabled: { PasteboardImage.mayHoldImage(.general) }
                    ) { [weak self] in
                        self?.handle(.recognizeClipboard, from: .menu)
                    },
                ]
            },
            .init(title: String(localized: "Pins"), systemImage: "pin.circle") { [weak self] in
                [
                    togglePins,
                    .init(
                        title: String(localized: "Unlock Pins"),
                        isEnabled: { [weak self] in self?.pins.hasLockedPins ?? false }
                    ) { [weak self] in
                        self?.pins.unlockAll()
                    },
                    .init(
                        title: String(localized: "Restore Closed Pin"),
                        isEnabled: { [weak self] in self?.pins.canRestoreClosedPin ?? false }
                    ) { [weak self] in
                        _ = self?.pins.restoreLastClosedPin()
                    },
                    .init(
                        title: String(localized: "Close All Pins"),
                        isEnabled: { [weak self] in !(self?.pins.isEmpty ?? true) }
                    ) { [weak self] in
                        self?.pins.closeAll()
                    },
                ]
            },
        ]
        // The pin commands that take a shortcut, as tiles in the launcher; the menus above have them too.
        let pinEntries: [StatusItemController.Entry] = [
            .init(
                title: String(localized: "Pin from Clipboard"),
                systemImage: "doc.on.clipboard",
                shortcut: .pinFromClipboard,
                isEnabled: { Self.clipboardMayHoldPin() }
            ) { [weak self] in
                self?.handle(.pinFromClipboard, from: .menu)
            },
            togglePins,
        ]
        let statusItem = StatusItemController(
            captureEntries: captureEntries + replayEntries() + textCaptureEntries,
            // The status menu holds these in Tools; the launcher lists them.
            toolEntries: toolEntries,
            imageEntries: imageEntries,
            pinEntries: pinEntries,
            historyEntries: [
                .init(
                    title: String(localized: "Annotate Latest Capture"),
                    systemImage: "pencil.tip.crop.circle",
                    shortcut: .annotateLatestCapture,
                    isEnabled: { [weak self] in self?.history.latestScreenshot() != nil }
                ) { [weak self] in self?.handle(.annotateLatestCapture, from: .menu) },
                .init(title: String(localized: "Capture History…"), systemImage: "clock.arrow.circlepath", shortcut: .openHistory) { [weak self] in
                    self?.usedFromMenu("openHistory")
                    self?.showHistory()
                },
                .init(
                    title: String(localized: "Restore Recently Closed"),
                    systemImage: "arrow.uturn.backward.circle",
                    shortcut: .restoreRecentlyClosed,
                    isEnabled: { [weak self] in self?.quickAccess.canRestoreRecentlyClosed ?? false }
                ) { [weak self] in
                    self?.handle(.restoreRecentlyClosed, from: .menu)
                },
            ],
            priorityEntries: [
                .init(title: String(localized: "Check for Updates…"), systemImage: "arrow.down.circle.fill",
                      isEnabled: { [weak self] in self?.updates.status.canCheck ?? false },
                      currentTitle: { [weak self] in self?.updates.menuTitle ?? "" },
                      isHidden: { [weak self] in self?.updates.status.waiting == nil }) { [weak self] in self?.updates.checkForUpdates() },
                .init(title: String(localized: "Update Model Packs…"), systemImage: "arrow.down.circle.fill",
                      currentTitle: { [weak self] in self?.packUpdates?.menuTitle ?? "" },
                      isHidden: { [weak self] in self?.packUpdates?.waiting.isEmpty ?? true }) { [weak self] in
                    self?.showSettings(.text, landingOn: SettingsWindowController.modelPacksRow)
                },
            ],
            appEntries: [
                .init(title: String(localized: "Getting Started…"), systemImage: "questionmark.circle") { [weak self] in self?.replayOnboarding() },
                .init(title: String(localized: "What’s New…"), systemImage: "sparkles") { [updates] in updates.showReleaseNotes() },
                .init(title: String(localized: "Join Discord"), systemImage: "bubble.left.and.bubble.right") { NSWorkspace.shared.open(CommunityInvite.discord) },
                .init(title: String(localized: "Donate"), systemImage: "heart") { [weak self] in self?.openDonationPage() },
            ],
            openSettings: { [weak self] in
                self?.usedFromMenu("openSettings")
                self?.showSettings()
            },
            // A shortcut's row in Settings › Shortcuts, lit up, or the pane's top for none.
            editShortcut: { [weak self] shortcut in self?.showSettings(.shortcuts, landingOn: shortcut?.title) },
            quit: { NSApp.terminate(nil) },
            debugEntries: debugMenuEntries(),
            updateEntries: [
                .init(
                    title: String(localized: "Check for Updates…"),
                    systemImage: "arrow.triangle.2.circlepath",
                    isEnabled: { [updates] in updates.canCheckForUpdates },
                    currentTitle: { [updates] in updates.menuTitle },
                    isHidden: { [updates] in updates.status.waiting != nil }
                ) { [updates] in updates.checkForUpdates() },
                .init(title: String(localized: "Updates"), children: { [updates] in [
                    .init(
                        title: String(localized: "Automatically check for updates"),
                        isChecked: { updates.automaticallyChecksForUpdates }
                    ) { updates.setAutomaticallyChecksForUpdates(!updates.automaticallyChecksForUpdates) },
                    .init(
                        title: String(localized: "Automatically download and install updates"),
                        isEnabled: { updates.automaticallyChecksForUpdates },
                        isChecked: { updates.automaticallyDownloadsUpdates }
                    ) { updates.setAutomaticallyDownloadsUpdates(!updates.automaticallyDownloadsUpdates) },
                ] }),
            ]
        )
        statusItem.onDrop = { [weak self] pasteboard in
            self?.usedFromMenu("captureText")
            return self?.textCapture.openPanel(from: pasteboard, source: String(localized: "Dropped Image")) ?? false
        }
        return statusItem
    }

    /// Counts a menu item's feature in usage data, under its usage-data name, where the item doesn't run a shortcut
    /// through `handle(_:from:)`, which counts it there.
    private func usedFromMenu(_ feature: String) {
        usageTelemetry?.recordFeature(feature, from: .menu)
    }

    private func moreAreaCapturesEntry() -> StatusItemController.Entry {
        .init(title: String(localized: "More Area Captures"), systemImage: "rectangle.dashed.badge.record") { [weak self] in
            [
                .init(
                    title: String(localized: "Capture Previous Area"),
                    shortcut: .capturePreviousArea,
                    isEnabled: { [weak self] in self?.captures.lastRecalledArea != nil }
                ) { [weak self] in
                    self?.handle(.capturePreviousArea, from: .menu)
                },
                .init(title: String(localized: "Capture Area and Copy"), shortcut: .captureAreaAndCopy) { [weak self] in self?.handle(.captureAreaAndCopy, from: .menu) },
                .init(title: String(localized: "Capture Area and Save"), shortcut: .captureAreaAndSave) { [weak self] in self?.handle(.captureAreaAndSave, from: .menu) },
                .init(title: String(localized: "Capture Area and Annotate"), shortcut: .captureAreaAndAnnotate) { [weak self] in self?.handle(.captureAreaAndAnnotate, from: .menu) },
                .init(
                    title: String(localized: "Capture Area and Upload"),
                    shortcut: .captureAreaAndUpload,
                    isHidden: { [weak self] in self?.uploads.destinations.menu.isHidden != false }
                ) { [weak self] in self?.handle(.captureAreaAndUpload, from: .menu) },
            ]
        }
    }

    private func customShortcutsEntry() -> StatusItemController.Entry {
        .init(
            title: String(localized: "Custom Shortcuts"),
            systemImage: "slider.horizontal.3",
            isHidden: { [weak self] in self?.customShortcuts.shortcuts.isEmpty != false }
        ) { [weak self] in
            guard let self else { return [] }
            return self.customShortcuts.shortcuts.map { preset in
                StatusItemController.Entry(
                    title: preset.displayTitle,
                    systemImage: preset.mode.symbolName,
                    shortcutName: preset.keyboardShortcutName,
                    isEnabled: { [weak self] in
                        guard let self else { return false }
                        let canUpload = uploads.canUpload
                        return canUpload || !preset.resolved(with: settings, hasUploadDestination: canUpload).explicitlyUploads
                    }
                ) { [weak self] in
                    self?.handleCustomShortcut(id: preset.id, from: .menu)
                }
            }
        }
    }

    /// The replay's menu bar entries: the displays to keep (with how saved clips sound), and Save.
    private func replayEntries() -> [StatusItemController.Entry] {
        guard #available(macOS 27, *), replay != nil else { return [] }
        return [
            .init(title: String(localized: "Keep Last 15 Seconds"), systemImage: "gobackward.15") { [weak self] in self?.replayMenu() ?? [] },
        ]
    }

    /// The replay's submenu, made each time it opens: saving what was kept, a checkmark for each display
    /// kept, then the sound saved clips keep.
    @available(macOS 27, *)
    private func replayMenu() -> [StatusItemController.Entry] {
        guard let replay else { return [] }
        var entries: [StatusItemController.Entry] = [
            .init(
                title: String(localized: "Save Last 15 Seconds"), shortcut: .saveReplay,
                isEnabled: { [weak replay] in replay?.canSave == true }
            ) { [weak self] in
                self?.handle(.saveReplay, from: .menu)
            },
            .separator,
            .header(String(localized: "Displays")),
        ]
        for display in displays.layout.displays {
            entries.append(.init(title: display.name, isChecked: { [weak replay] in replay?.isKeeping(display.id) == true }) { [weak self, weak replay] in
                guard self?.permissions.status(of: .screenRecording) == .granted else {
                    self?.showOnboarding()
                    return
                }
                replay?.toggle(display)
            })
        }
        entries.append(.separator)
        entries.append(.header(String(localized: "Sound in Saved Clips")))
        for sound in ReplaySound.allCases {
            let title = switch sound {
            case .all: String(localized: "System and Microphone")
            case .system: String(localized: "System Only")
            case .microphone: String(localized: "Microphone Only")
            case .none: String(localized: "No Sound")
            }
            // Without microphone access only the system's sound is kept: the choices with the microphone
            // step back, their check kept for when access comes back.
            let needsMicrophone = sound.keepsMicrophone
            entries.append(.init(
                title: title,
                isEnabled: { [weak self] in !needsMicrophone || self?.permissions.status(of: .microphone) != .denied },
                isChecked: { [weak self] in self?.settings.replaySound == sound }
            ) { [weak self] in
                self?.settings.replaySound = sound
            })
        }
        return entries
    }
}
