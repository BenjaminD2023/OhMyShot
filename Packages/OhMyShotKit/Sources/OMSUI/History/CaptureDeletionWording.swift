import Foundation

/// How a Quick Access card and Capture History name taking a capture away: Move to Trash, or Delete while
/// Settings › General › Deleting says captures are erased at once. The command, its key, and Undo's few seconds are
/// the same either way; only what happens once the wait is over differs.
struct CaptureDeletionWording {
    let immediately: Bool

    init(immediately: Bool) {
        self.immediately = immediately
    }

    /// The command: a button's name, a menu item, a VoiceOver action.
    var action: String {
        immediately ? String(localized: "Delete", bundle: .module) : String(localized: "Move to Trash", bundle: .module)
    }

    /// What has happened, while Undo can still bring the capture back.
    var done: String {
        immediately ? String(localized: "Deleted", bundle: .module) : String(localized: "Moved to Trash", bundle: .module)
    }

    /// The command failed.
    var failed: String {
        immediately ? String(localized: "Couldn’t Delete", bundle: .module) : String(localized: "Couldn’t Move to Trash", bundle: .module)
    }

    /// The command's symbol: a bin with a cross says the Trash is passed by.
    var symbol: String {
        immediately ? "xmark.bin" : "trash"
    }
}
