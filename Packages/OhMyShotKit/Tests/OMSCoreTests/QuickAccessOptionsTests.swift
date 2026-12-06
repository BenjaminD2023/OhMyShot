import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

/// How Quick Access cards are sized and placed, and what Settings keeps about them.
struct QuickAccessOptionsTests {
    @Test func mediumIsTodaysCard() {
        #expect(QuickAccessSize.medium.cardWidth == CardPicture.width)
        #expect(QuickAccessSize.medium.tallest == CardPicture.tallest)
    }

    @Test func theSizesScaleTheCardAndItsTallestTogether() {
        #expect(QuickAccessSize.small.cardWidth == 180 && QuickAccessSize.small.tallest == 141)
        #expect(QuickAccessSize.large.cardWidth == 260 && QuickAccessSize.large.tallest == 203)
    }

    @Test func aCardIsAsTallAsItsPictureWithinTheBounds() {
        // 4:3 at 220 is 165; a wide screen shot is cut at the shortest; a tall one at the tallest.
        #expect(QuickAccessSize.medium.cardHeight(pixelWidth: 800, pixelHeight: 600) == 165)
        #expect(QuickAccessSize.medium.cardHeight(pixelWidth: 3440, pixelHeight: 1440) == 100)
        #expect(QuickAccessSize.medium.cardHeight(pixelWidth: 600, pixelHeight: 1200) == 172)
        #expect(QuickAccessSize.small.cardHeight(pixelWidth: 1000, pixelHeight: 1000) == 141)
        #expect(QuickAccessSize.large.cardHeight(pixelWidth: 800, pixelHeight: 600) == 195)
        #expect(QuickAccessSize.large.cardHeight(pixelWidth: 4000, pixelHeight: 100) == 100)
    }

    @Test func theCardsStandInTheChosenCorner() {
        let visible = CGRect(x: 0, y: 23, width: 1440, height: 877)
        let margin: CGFloat = 34
        let width: CGFloat = 220 + margin * 2
        let left = QuickAccessPlacement.panelFrame(corner: .bottomLeft, visible: visible, panelWidth: width, panelHeight: 300, margin: margin)
        let right = QuickAccessPlacement.panelFrame(corner: .bottomRight, visible: visible, panelWidth: width, panelHeight: 300, margin: margin)
        let topLeft = QuickAccessPlacement.panelFrame(corner: .topLeft, visible: visible, panelWidth: width, panelHeight: 300, margin: margin)
        let topRight = QuickAccessPlacement.panelFrame(corner: .topRight, visible: visible, panelWidth: width, panelHeight: 300, margin: margin)
        // The cards, inside the panel's margin, are 26 pt from the side and from the bottom or top.
        #expect(left.minX + margin == visible.minX + QuickAccessPlacement.edge)
        #expect(right.maxX - margin == visible.maxX - QuickAccessPlacement.edge)
        #expect(left.minY + margin == visible.minY + QuickAccessPlacement.edge)
        #expect(right.minY == left.minY)
        #expect(topLeft.minX == left.minX)
        #expect(topRight.maxX == right.maxX)
        #expect(topLeft.maxY - margin == visible.maxY - QuickAccessPlacement.edge)
        #expect(topRight.maxY == topLeft.maxY)
        #expect(left.width == width && right.height == 300)
        #expect(QuickAccessCorner.topLeft.isTop && QuickAccessCorner.topRight.isTop)
        #expect(!QuickAccessCorner.bottomLeft.isTop && !QuickAccessCorner.bottomRight.isTop)
        #expect(QuickAccessCorner.topLeft.slidesFromLeft && QuickAccessCorner.bottomLeft.slidesFromLeft)
        #expect(!QuickAccessCorner.topRight.slidesFromLeft && !QuickAccessCorner.bottomRight.slidesFromLeft)
    }

    @Test func aStackIsNoTallerThanTheDisplayLessItsEdges() {
        #expect(QuickAccessPlacement.tallestStack(visible: CGRect(x: 0, y: 0, width: 1000, height: 800)) == 748)
    }

    @Test func thePanelStaysOnAnUpperDisplayWhenItsMarginCrossesTheSeam() {
        let main = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let upper = CGRect(x: 960, y: 1440, width: 1600, height: 900)
        let requested = QuickAccessPlacement.panelFrame(
            corner: .bottomLeft, visible: upper, panelWidth: 288, panelHeight: 420, margin: 34
        )

        let corrected = QuickAccessPlacement.keepingPanelOnDisplay(
            requested, display: upper, neighboringDisplays: [main]
        )

        #expect(corrected == CGRect(x: 952, y: 1440, width: 288, height: 420))
        #expect(corrected.intersection(main).isEmpty)
    }

    @Test func theStackFollowsThePointerOnlyWhenAskedTo() {
        #expect(QuickAccessPlacement.display(forCaptureOn: 1, pointerOn: 2, followsPointer: false) == 1)
        #expect(QuickAccessPlacement.display(forCaptureOn: 1, pointerOn: 2, followsPointer: true) == 2)
        // A pointer that is on no display leaves it where the capture was taken.
        #expect(QuickAccessPlacement.display(forCaptureOn: 1, pointerOn: nil, followsPointer: true) == 1)
    }
}

/// Where the small buttons of a card stand.
struct CardControlLayoutTests {
    @Test func aColumnHoldsAsManyButtonsAsTheCardIsTallEnoughFor() {
        #expect(CardControlLayout.rows(height: 60) == 0)
        #expect(CardControlLayout.rows(height: 80) == 1)
        #expect(CardControlLayout.rows(height: 100) == 2)
        #expect(CardControlLayout.rows(height: 130) == 3)
        #expect(CardControlLayout.rows(height: 172) == 4)
        #expect(CardControlLayout.rows(height: 100, reserve: 24) == 1)
    }

    private let screenshot: [CardControlLayout.Extra] = [.annotate, .pin, .upload, .recognizeText, .trash]

    /// An upload that starts or ends takes Upload away or brings it back, and no other button moves: a click aimed at
    /// Recognize Text or Trash lands where it was aimed.
    @Test func uploadComingOrGoingMovesNoOtherButton() {
        let with = CardControlLayout.slots(for: screenshot, onRecording: false, height: 172)
        let without = CardControlLayout.slots(for: screenshot.filter { $0 != .upload }, onRecording: false, height: 172)
        #expect(with.enumerated().filter { screenshot[$0.offset] != .upload }.map(\.element) == without)
        #expect(without == [.init(side: .leading, row: 0), .init(side: .leading, row: 1), .init(side: .trailing, row: 0), .init(side: .trailing, row: 1)])
    }

    @Test func trashIsNeverBesideClose() {
        for height in stride(from: CGFloat(100), through: 203, by: 1) {
            for onRecording in [false, true] {
                let slots = CardControlLayout.slots(for: [.trash], onRecording: onRecording, height: height, leadingReserve: onRecording ? 24 : 0)
                #expect(slots[0] != CardControlLayout.Slot(side: .leading, row: 0))
            }
        }
    }

    /// A 100 pt card has two places a side: Upload, last on its side, goes to the menu.
    @Test func aCardTooShortForAButtonsPlaceLeavesItToTheMenu() {
        let slots = CardControlLayout.slots(for: screenshot, onRecording: false, height: 100)
        #expect(slots.compactMap(\.self).count == 4)
        #expect(slots[2] == nil)
        #expect(CardControlLayout.slots(for: screenshot, onRecording: false, height: 130).allSatisfy { $0 != nil })
    }

    /// A recording's leading column stops above its length badge.
    @Test func aReservedLeadingColumnTakesFewerButtons() {
        let short = CardControlLayout.slots(for: [.annotate, .upload, .trash], onRecording: true, height: 100, leadingReserve: 24)
        #expect(short == [.init(side: .leading, row: 0), nil, .init(side: .trailing, row: 0)])
        let tall = CardControlLayout.slots(for: [.annotate, .upload, .trash], onRecording: true, height: 130, leadingReserve: 24)
        #expect(tall[1] == .init(side: .leading, row: 1))
    }

    @Test func slotsLieUnderTheCornerButtonsAtTheCardsSides() {
        let first = CardControlLayout.Slot(side: .leading, row: 0)
        let second = CardControlLayout.Slot(side: .trailing, row: 1)
        // 8 pt in, a 24 pt corner button and a 6 pt gap above the first row.
        #expect(CardControlLayout.top(of: first) == 38)
        #expect(CardControlLayout.top(of: second) == 68)
        #expect(CardControlLayout.left(of: first, width: 220) == 8)
        #expect(CardControlLayout.left(of: second, width: 220) == 188)
        // The last row ends 8 pt above the bottom of the shortest card.
        #expect(CardControlLayout.top(of: second) + CardControlLayout.buttonSize <= QuickAccessSize.shortest - CardControlLayout.inset)
    }

    /// A short card packs its columns; a taller one runs each from its top to its bottom: three buttons a side stand at
    /// the top, the middle, and the bottom.
    @Test func aTallerCardSpreadsEachColumnFromTopToBottom() {
        let extras: [CardControlLayout.Extra] = [.annotate, .pin, .recognizeText, .trash]
        #expect(CardControlLayout.spacing(on: .leading, for: extras, onRecording: false, height: 100) == CardControlLayout.gap)
        for side in [CardControlLayout.Side.leading, .trailing] {
            let spacing = CardControlLayout.spacing(on: side, for: extras, onRecording: false, height: 172)
            #expect(spacing == 42)
            let middle = CardControlLayout.top(of: .init(side: side, row: 0), spacing: spacing) + CardControlLayout.buttonSize / 2
            #expect(middle == 86)
            #expect(CardControlLayout.top(of: .init(side: side, row: 1), spacing: spacing) + CardControlLayout.buttonSize == 172 - CardControlLayout.inset)
        }
        // With Upload the leading column has four, still from top to bottom.
        let spacing = CardControlLayout.spacing(on: .leading, for: extras + [.upload], onRecording: false, height: 172)
        #expect(CardControlLayout.top(of: .init(side: .leading, row: 2), spacing: spacing) + CardControlLayout.buttonSize == 172 - CardControlLayout.inset)
        // A recording's leading column stops above its length badge.
        let recording = CardControlLayout.spacing(on: .leading, for: [.annotate, .upload, .trash], onRecording: true, height: 172, reserve: 24)
        #expect(CardControlLayout.top(of: .init(side: .leading, row: 1), spacing: recording) + CardControlLayout.buttonSize <= 172 - CardControlLayout.inset - 24)
    }
}

@MainActor
struct QuickAccessSettingsTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test func cardsKeepTodaysLookAndCloseAfterThreeSecondsByDefault() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SettingsStore(defaults: defaults).quickAccessPreferences
        #expect(preferences == QuickAccessPreferences())
        #expect(preferences.corner == .bottomLeft && preferences.size == .medium)
        #expect(!preferences.onPointerDisplay)
        #expect(preferences.closeAfter == 3 && preferences.closeInterval == 3 && preferences.closeAction == .close)
        #expect(SettingsStore.quickAccessCloseDelays == [0, 1, 2, 3, 5, 10, 20, 30, 60])
    }

    @Test func theChoicesAreKept() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.quickAccessCorner = .topRight
        settings.quickAccessSize = .large
        settings.quickAccessOnPointerDisplay = true
        settings.quickAccessCloseAfter = 20
        settings.quickAccessCloseAction = .saveAndClose
        settings.quickAccessClosesAfterAction = false
        let kept = SettingsStore(defaults: defaults).quickAccessPreferences
        #expect(kept == QuickAccessPreferences(
            corner: .topRight, size: .large, onPointerDisplay: true, closeAfter: 20, closeAction: .saveAndClose, closesAfterAction: false
        ))
        #expect(kept.closeInterval == 20)
        #expect(!kept.closesAfterAction)
    }

    @Test func theThreeSecondDelayAndAnExplicitNeverChoiceSurviveReloading() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.quickAccessCloseAfter = 0
        #expect(SettingsStore(defaults: defaults).quickAccessPreferences.closeInterval == nil)
        settings.quickAccessCloseAfter = 3
        #expect(SettingsStore(defaults: defaults).quickAccessPreferences.closeInterval == 3)
    }

    @Test(arguments: [0, 1, 2, 3, 5, 10, 20, 30, 60])
    func existingDelayChoicesIncludingNeverArePreserved(_ seconds: Int) throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(seconds, forKey: "quickAccessCloseAfter")
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.quickAccessCloseAfter == seconds)
        #expect(settings.quickAccessPreferences.closeInterval == (seconds == 0 ? nil : TimeInterval(seconds)))
    }

    @Test(arguments: [0, 1, 2, 3, 5, 10, 20, 30, 60])
    func everyOfferedDelaySurvivesRelaunch(seconds: Int) throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.quickAccessCloseAfter = seconds
        let restored = SettingsStore(defaults: defaults)
        #expect(restored.quickAccessCloseAfter == seconds)
        #expect(restored.quickAccessPreferences.closeInterval == (seconds == 0 ? nil : TimeInterval(seconds)))
    }

    @Test func screenshotCardDelayAndTextToolPreferencesAreIndependent() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.showTextResult = true
        settings.textRecognitionWrapsText = false
        settings.quickAccessCloseAfter = 1
        let restored = SettingsStore(defaults: defaults)
        #expect(restored.quickAccessCloseAfter == 1)
        #expect(restored.showTextResult)
        #expect(!restored.textRecognitionWrapsText)
        restored.showTextResult = false
        restored.textRecognitionWrapsText = true
        #expect(SettingsStore(defaults: defaults).quickAccessCloseAfter == 1)
    }

    @Test func closingTakesAnUnsavedCaptureOnlyWithHistoryOffAndTimedCloseOn() {
        let closes = QuickAccessPreferences(closeAfter: 10, closeAction: .close)
        #expect(closes.closingDiscardsUnsavedCaptures(history: .never))
        #expect(!closes.closingDiscardsUnsavedCaptures(history: .oneDay))
        #expect(!closes.closingDiscardsUnsavedCaptures(history: .oneWeek))
        // Saving first keeps a copy, and cards that stay until closed are the person's to close.
        #expect(!QuickAccessPreferences(closeAfter: 10, closeAction: .saveAndClose).closingDiscardsUnsavedCaptures(history: .never))
        #expect(!QuickAccessPreferences(closeAfter: 0, closeAction: .close).closingDiscardsUnsavedCaptures(history: .never))
        #expect(QuickAccessPreferences().closingDiscardsUnsavedCaptures(history: .never))
        #expect(!QuickAccessPreferences().closingDiscardsUnsavedCaptures(history: .oneWeek))
    }

    @Test func aDelaySettingsDoesNotOfferFallsBackToThreeSeconds() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(7, forKey: "quickAccessCloseAfter")
        defaults.set("middle", forKey: "quickAccessCorner")
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.quickAccessCloseAfter == 3)
        #expect(settings.quickAccessCorner == .bottomLeft)
        #expect(SettingsStore.quickAccessCloseDelays.first == 0)
    }

    @Test func anInvalidStoredDelayDoesNotBecomeNever() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("invalid", forKey: "quickAccessCloseAfter")
        #expect(SettingsStore(defaults: defaults).quickAccessCloseAfter == 3)
    }
}

/// Cards made any width by dragging a card's inner edge, and put anywhere by dragging with Option held (#90).
struct QuickAccessCustomPlacementTests {
    private let margin: CGFloat = 34

    @Test func aDraggedWidthIsKeptAsItsPointsAndThePresetsByName() {
        #expect(QuickAccessSize(rawValue: "small") == .small)
        #expect(QuickAccessSize(rawValue: "large")?.rawValue == "large")
        let custom = QuickAccessSize(width: 312.4)
        #expect(custom.cardWidth == 312 && custom.rawValue == "312" && !custom.isPreset)
        #expect(QuickAccessSize(rawValue: "312") == custom)
        #expect(QuickAccessSize(rawValue: "9000")?.cardWidth == QuickAccessSize.widest)
        #expect(QuickAccessSize(rawValue: "20")?.cardWidth == QuickAccessSize.narrowest)
        #expect(QuickAccessSize(rawValue: "huge") == nil)
        #expect(QuickAccessSize(rawValue: "nan") == nil)
        #expect(QuickAccessSize(width: 220) == .medium && QuickAccessSize(width: 220).isPreset)
    }

    @Test func anEdgeLetGoNearAPresetIsThatPreset() {
        #expect(QuickAccessSize.dragged(to: 223) == .medium)
        #expect(QuickAccessSize.dragged(to: 257) == .large)
        #expect(QuickAccessSize.dragged(to: 230).cardWidth == 230)
        #expect(QuickAccessSize.dragged(to: 100) == .small)
        #expect(QuickAccessSize.dragged(to: 1000).cardWidth == QuickAccessSize.widest)
    }

    @Test func aWiderCardStandsTallerInProportion() {
        let custom = QuickAccessSize(width: 330)
        #expect(custom.tallest == 258)
        #expect(custom.cardHeight(pixelWidth: 800, pixelHeight: 600) == 247.5)
        #expect(custom.cardHeight(pixelWidth: 4000, pixelHeight: 100) == QuickAccessSize.shortest)
    }

    @Test func theOffsetMovesTheCardsInFromTheirCorner() {
        let visible = CGRect(x: 0, y: 23, width: 1440, height: 877)
        let width: CGFloat = 220 + margin * 2, offset = CGSize(width: 300, height: 120)
        let left = QuickAccessPlacement.panelFrame(corner: .bottomLeft, visible: visible, panelWidth: width, panelHeight: 300, margin: margin, offset: offset)
        let topRight = QuickAccessPlacement.panelFrame(corner: .topRight, visible: visible, panelWidth: width, panelHeight: 300, margin: margin, offset: offset)
        #expect(left.minX + margin == visible.minX + QuickAccessPlacement.edge + 300)
        #expect(left.minY + margin == visible.minY + QuickAccessPlacement.edge + 120)
        #expect(topRight.maxX - margin == visible.maxX - QuickAccessPlacement.edge - 300)
        #expect(topRight.maxY - margin == visible.maxY - QuickAccessPlacement.edge - 120)
    }

    @Test func theOffsetGivesWaySoTheCardsStayOnTheDisplay() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let frame = QuickAccessPlacement.panelFrame(
            corner: .bottomLeft, visible: visible, panelWidth: 220 + margin * 2, panelHeight: 300 + margin * 2, margin: margin,
            offset: CGSize(width: 5000, height: 5000)
        )
        let cards = frame.insetBy(dx: margin, dy: margin)
        #expect(cards.maxX == visible.maxX - QuickAccessPlacement.edge)
        #expect(cards.maxY == visible.maxY - QuickAccessPlacement.edge)
        let backwards = QuickAccessPlacement.panelFrame(
            corner: .bottomLeft, visible: visible, panelWidth: 288, panelHeight: 368, margin: margin, offset: CGSize(width: -50, height: -50)
        )
        #expect(backwards == QuickAccessPlacement.panelFrame(corner: .bottomLeft, visible: visible, panelWidth: 288, panelHeight: 368, margin: margin))
    }

    @Test func cardsPutDownKeepToTheNearestCornerAndStayWhereTheyWerePut() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        // Near the top right: 100 in from the right and 50 down from the top, beyond the usual 26.
        let cards = CGRect(x: 1000 - 26 - 100 - 220, y: 800 - 26 - 50 - 300, width: 220, height: 300)
        let placed = QuickAccessPlacement.placement(ofCards: cards, in: visible)
        #expect(placed.corner == .topRight && placed.offset == CGSize(width: 100, height: 50))
        let frame = QuickAccessPlacement.panelFrame(
            corner: placed.corner, visible: visible, panelWidth: 220 + margin * 2, panelHeight: 300 + margin * 2, margin: margin,
            offset: placed.offset
        )
        #expect(frame.insetBy(dx: margin, dy: margin) == cards)
        // Put back within a few points of a corner's place, or past it, they are in the corner itself.
        let home = QuickAccessPlacement.placement(ofCards: CGRect(x: 31, y: 16, width: 220, height: 300), in: visible)
        #expect(home.corner == .bottomLeft && home.offset == .zero)
    }
}
