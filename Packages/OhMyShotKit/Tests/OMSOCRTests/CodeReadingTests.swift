import CoreGraphics
import Testing
@testable import OMSOCR

struct CodeReadingTests {
    private func row(_ text: String, y: CGFloat = 0, height: CGFloat = 20, confidence: Float = 0.5) -> OCRLine {
        OCRLine(text: text, box: CGRect(x: 30, y: y, width: 500, height: height), confidence: confidence)
    }

    @Test func independentAgreementSelectsTheWholeObservation() {
        let first = row("function f（｛ x =O ｝）｛")
        let ordinary = row("function f(1 x = 0 r) {")
        var retry = row("function f({ x = 0 }) {", confidence: 0.9)
        retry.box = CGRect(x: 32, y: 1, width: 480, height: 18)
        retry.wrapsToNextLine = false
        #expect(VisionPipeline.needsCodeRetry([first], latin: [ordinary]))
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary], retry: [retry]) == [retry])
    }

    @Test func casingAndUnconfirmedDelimitersKeepTheOrdinaryReading() {
        let first = row("call（value）；")
        let ordinary = row("call(Value);")
        #expect(!VisionPipeline.needsCodeRetry([first], latin: [ordinary]))
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary], retry: [row("call(value);")]) == [ordinary])
        let damaged = row("call1Value);")
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [damaged], retry: [row("call[Value];")]) == [damaged])
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [damaged], retry: []) == [damaged])
    }

    @Test func missingPunctuationRowsAreRetainedWithoutDuplicatingOrInventingText() {
        let first = [row("run（x）"), row("）；", y: 30)]
        let ordinary = [row("run(x)")]
        #expect(VisionPipeline.reconcileCodeRows(first, latin: ordinary, retry: []).map(\.text) == ["run(x)", ");"])
        let complete = ordinary + [row(");", y: 30)]
        #expect(VisionPipeline.reconcileCodeRows(first, latin: complete, retry: []) == complete)
        #expect(VisionPipeline.reconcileCodeRows([row("forgotten words", y: 30), row("123", y: 60)], latin: [], retry: []).isEmpty)
        #expect(VisionPipeline.reconcileCodeRows([row("）；", y: 30)], latin: [row("something", y: 30)], retry: []).map(\.text) == ["something"])
    }

    @Test func splitMergedAndAmbiguousRowsCannotSupplyReplacements() {
        let first = row("f（｛x｝）；")
        let ordinary = row("f(1xr);")
        let correct = row("f({x});")
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary], retry: [correct, correct]) == [ordinary])
        #expect(VisionPipeline.reconcileCodeRows([first, row("another", y: 10)], latin: [ordinary], retry: [correct]) == [ordinary])
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary, ordinary], retry: [correct]) == [ordinary, ordinary])
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary], retry: [row("f({x});", y: 100)]) == [ordinary])
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary], retry: [row("f({中文});")]) == [ordinary])
        #expect(VisionPipeline.reconcileCodeRows([first], latin: [ordinary], retry: [row("farTooMuchUnrelatedText({stillNotTheSameRow});")]) == [ordinary])
    }

    @Test func enlargementHasFiniteDimensionAndPixelBounds() {
        #expect(VisionPipeline.canEnlargeCode(CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        #expect(!VisionPipeline.canEnlargeCode(CGRect(x: 0, y: 0, width: 1001, height: 1000)))
        #expect(!VisionPipeline.canEnlargeCode(CGRect(x: 0, y: 0, width: 2049, height: 10)))
        #expect(!VisionPipeline.canEnlargeCode(CGRect(x: 0, y: 0, width: 10, height: 2049)))
        #expect(!VisionPipeline.canEnlargeCode(.zero))
        #expect(!VisionPipeline.canEnlargeCode(.infinite))
    }
}
