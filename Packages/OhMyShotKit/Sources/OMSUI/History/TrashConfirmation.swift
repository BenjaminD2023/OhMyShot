import OMSCore
import SwiftUI

/// Captures to move to the Trash, waiting for the user to confirm it: more than one selected, or every capture the
/// window shows.
struct TrashRequest: Identifiable {
    let id = UUID()
    let items: [HistoryItem]
    /// Every capture in the history, nothing left out by the Show filter or a search.
    let isEverything: Bool

    /// How many of them are in Favorites, which go to the Trash with the rest.
    var favoriteCount: Int { items.filter(\.isFavorite).count }
}

extension View {
    /// Asks before captures leave the history. Moving one capture with its button, its menu, or ⌘⌫ never asks, as in
    /// Finder. `immediately` says they are erased rather than moved to the Trash (Settings › General › Deleting).
    func confirmingTrash(
        _ request: Binding<TrashRequest?>, immediately: Bool = false, apply: @escaping ([HistoryItem]) -> Void
    ) -> some View {
        confirmationDialog(
            Self.trashTitle(request.wrappedValue, immediately: immediately),
            isPresented: Binding(get: { request.wrappedValue != nil }, set: { if !$0 { request.wrappedValue = nil } }),
            presenting: request.wrappedValue
        ) { request in
            Button(role: .destructive) {
                apply(request.items)
            } label: {
                Text(verbatim: CaptureDeletionWording(immediately: immediately).action)
            }
        } message: { request in
            // The Trash keeps the files, but what made them captures (the record, the marks, the text) goes now.
            let favorites = request.favoriteCount
            Text(Sentences.joined(
                immediately
                    ? String(localized: "They are erased with their marks and text, and can’t be put back from the Trash. Copies you saved elsewhere are not affected.", bundle: .module)
                    : String(localized: "They leave Capture History with their marks and text, and putting them back from the Trash doesn’t bring them back here. Copies you saved elsewhere are not affected.", bundle: .module),
                favorites > 0 ? String(localized: "This includes \(favorites) favorites.", bundle: .module) : nil
            ))
        }
    }

    private static func trashTitle(_ request: TrashRequest?, immediately: Bool) -> Text {
        guard let request else { return Text(verbatim: "") }
        if immediately {
            return request.isEverything
                ? Text("Delete All ^[\(request.items.count) Capture](inflect: true)?", bundle: .module)
                : Text("Delete ^[\(request.items.count) Capture](inflect: true)?", bundle: .module)
        }
        return request.isEverything
            ? Text("Move All ^[\(request.items.count) Capture](inflect: true) to the Trash?", bundle: .module)
            : Text("Move ^[\(request.items.count) Capture](inflect: true) to the Trash?", bundle: .module)
    }
}
