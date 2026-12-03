import Testing
@testable import OMSUI

/// A card and Capture History say Delete, with a crossed bin, while captures are erased at once.
struct CaptureDeletionWordingTests {
    @Test func theTrashUnlessDeletedAtOnce() {
        let trash = CaptureDeletionWording(immediately: false), delete = CaptureDeletionWording(immediately: true)
        #expect(trash.action == "Move to Trash" && trash.done == "Moved to Trash" && trash.symbol == "trash")
        #expect(delete.action == "Delete" && delete.done == "Deleted" && delete.symbol == "xmark.bin")
        #expect(trash.failed != delete.failed)
    }
}
