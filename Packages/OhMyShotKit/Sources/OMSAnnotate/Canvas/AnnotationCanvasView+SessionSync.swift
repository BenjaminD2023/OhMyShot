import AppKit
import OMSDesign

extension AnnotationCanvasView {
    func sessionChanged(_ event: AnnotationSession.Event) {
        switch event {
        case .document:
            syncChangedDocument()
            updateSuggestions()
        case .selection:
            syncChangedSelection()
            updateSuggestions()
            updateAccessibility()
        case .tool:
            toolChanged()
            updateSuggestions()
            updateAccessibility()
        case .history:
            // A drag that moved an image has ended: blurs show what is now under them, and magnifiers show the blurs.
            refreshRedactionsIfNeeded()
            updateLenses()
        case .settings:
            cancelUnavailableColorPicker()
        case .suggestions:
            redactionSuggestionsChanged()
        case .textLines:
            textLinesChanged()
        }
    }

    func cancelUnavailableColorPicker() {
        if isPickingColor, !canPickColor { cancelColorPicker() }
    }

    /// Whether the redaction tool's open suggestions should be shown: while Redact is in hand, or while
    /// a redaction mark is selected so the remaining suggestions stay visible beside it.
    var showsRedactionSuggestions: Bool {
        session.tool == .redact || session.currentKind == .redact
    }

    private func redactionSuggestionsChanged() {
        let finished = !session.isFindingRedactions
        updateSuggestions(fadingIn: finished)
        updateAccessibility()
        let count = session.openRedactionSuggestions.count
        guard finished, showsRedactionSuggestions else { return }
        // VoiceOver hears the end of the reading even when it found nothing, was partial, or failed.
        VoiceOver.announce(redactionAnnouncement(count: count), from: self, priority: .medium)
    }

    private func redactionAnnouncement(count: Int) -> String {
        if session.couldNotFindRedactions {
            String(localized: "Couldn’t read text", bundle: .module)
        } else if session.readingStatus(for: .redact) == .partial {
            count > 0
                ? String(localized: "\(count) suggestions to redact. Scan incomplete.", bundle: .module)
                : String(localized: "Scan incomplete. No suggestions found yet.", bundle: .module)
        } else if count > 0 {
            String(localized: "\(count) suggestions to redact", bundle: .module)
        } else {
            String(localized: "No suggestions to redact", bundle: .module)
        }
    }

    private func textLinesChanged() {
        // A pointer resting on text takes the text cursor once the lines are known.
        if !isDragging { refreshCursorAtPointer() }
        guard !session.isFindingTextLines, session.tool == .highlighter else { return }
        // VoiceOver hears whether highlights will snap, even when no text was found, or the reading
        // failed.
        let count = session.textLines.count
        VoiceOver.announce(
            session.couldNotFindTextLines
                ? String(localized: "Couldn’t read text", bundle: .module)
                : count > 0
                ? String(localized: "\(count) lines of text to highlight", bundle: .module)
                : String(localized: "No text to highlight", bundle: .module),
            from: self,
            priority: .medium
        )
    }
}
