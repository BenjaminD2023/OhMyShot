import CoreGraphics
import Foundation
import Testing
@testable import OMSCapture

struct ScrollingFrameAdmissionTests {
    @Test func boxedAndDictionaryDirtyRectsAreBothCountedAndClipped() {
        let rects: [Any] = [
            NSValue(rect: CGRect(x: 95, y: 10, width: 10, height: 10)),
            CGRect(x: 5, y: 5, width: 5, height: 10).dictionaryRepresentation,
        ]
        #expect(ScrollingCapture.changedFraction(rects, width: 100, height: 100) == 0.04)
    }

    @Test func anyUndecodableEntryLeavesTheFrameEligible() {
        let good = NSValue(rect: .zero)
        for bad: Any in [NSValue(point: .zero), NSNumber(value: 1), NSDictionary(), "not a rectangle"] as [Any] {
            #expect(ScrollingCapture.changedFraction([good, bad], width: 100, height: 100) == nil)
            #expect(!ScrollingCapture.skipsSliver([good, bad], after: 1, width: 100, height: 100))
        }
    }

    @Test func theSeedCannotBeSkippedEvenWhenNoPixelsAreMarkedDirty() {
        let sliver = NSValue(rect: CGRect(x: 0, y: 0, width: 1, height: 8))
        for rects in [[], [sliver]] {
            #expect(!ScrollingCapture.skipsSliver(rects, after: 0, width: 100, height: 100))
            #expect(ScrollingCapture.skipsSliver(rects, after: 1, width: 100, height: 100))
        }
        #expect(!ScrollingCapture.skipsSliver(nil, after: 1, width: 100, height: 100))
    }
}
