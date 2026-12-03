import AppKit

extension StudioWindowController {
    func confirmExternalCopy(for sender: NSWindow) {
        let alert = Self.externalCopyAlert()
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            askingToClose = false
            switch response {
            case .alertFirstButtonReturn:
                exportProjectPackage(closeAfterSaving: true)
            case .alertSecondButtonReturn:
                prepareClose(.exportAndSave)
            case .alertThirdButtonReturn:
                skipExportOnClose = true
                prepareClose(.discard)
            default:
                completeClose(saved: false)
            }
        }
    }

    static func externalCopyAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Save this recording before closing?", bundle: .module)
        alert.informativeText = String(localized: "Capture History is set to Never. Export an editable project package or the edited movie to keep a copy.", bundle: .module)
        // Named as the Save menu names it, so it can be found again there.
        alert.addButton(withTitle: String(localized: "Export Project Package…", bundle: .module))
        alert.addButton(withTitle: String(localized: "Export and Close", bundle: .module))
        alert.addButton(withTitle: String(localized: "Discard Recording", bundle: .module)).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module)).keyEquivalent = "\u{1b}"
        return alert
    }

    func confirmCancelledExport(for sender: NSWindow) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Close without exporting?", bundle: .module)
        alert.informativeText = String(localized: "Your project edits are saved and can be exported whenever you reopen this recording from Capture History.", bundle: .module)
        alert.addButton(withTitle: String(localized: "Close Without Exporting", bundle: .module))
        alert.addButton(withTitle: String(localized: "Export and Close", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        alert.beginSheetModal(for: sender) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn:
                    self.skipExportOnClose = true
                    self.prepareClose()
                case .alertSecondButtonReturn:
                    self.cancelledExportProject = nil
                    self.skipExportOnClose = false
                    self.prepareClose()
                default:
                    break
                }
            }
        }
    }
}
