import Foundation
import OMSCore
import Testing

@MainActor
struct SettingsAndAutomationAuditTests {
    @Test func inheritedCopySurvivesRemovingTheLastDestination() throws {
        let suite = "PresetUpload-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.uploadAfterCapture = true
        settings.copyLinkAfterUpload = true
        settings.copyAfterCapture = true
        settings.saveAfterCapture = false
        settings.showQuickAccess = false
        var preset = CustomCaptureShortcut(name: "Upload")

        let withDestination = preset.resolved(with: settings)
        #expect(withDestination.uploads && !withDestination.copies)
        let withoutDestination = preset.resolved(with: settings, hasUploadDestination: false)
        #expect(withoutDestination.copies && !withoutDestination.uploads && !withoutDestination.explicitlyUploads)
        #expect(!withoutDestination.saves && !withoutDestination.showsQuickAccess && !withoutDestination.pins)

        preset.afterCapture.copy = false
        #expect(!preset.resolved(with: settings, hasUploadDestination: false).copies)
        preset.afterCapture.copy = true
        #expect(preset.resolved(with: settings).copies)
        preset.afterCapture.upload = true
        #expect(preset.resolved(with: settings, hasUploadDestination: false).explicitlyUploads)
        preset.afterCapture.copy = nil
        settings.copyLinkAfterUpload = false
        #expect(preset.resolved(with: settings).copies)
    }

    @Test func hiddenDeliveryOverridesNeverPreemptMarkUpInPlace() throws {
        let suite = "InPlaceOverrides-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.copyAfterCapture = true
        settings.saveAfterCapture = true
        settings.showQuickAccess = true
        settings.uploadAfterCapture = true
        var legacy = CustomCaptureShortcut(name: "Mark up", mode: .area)
        legacy.afterCapture.annotate = .inPlace
        legacy.afterCapture.upload = true
        legacy.afterCapture.pin = true
        legacy.afterCapture.save = true
        legacy.afterCapture.copy = true
        legacy.afterCapture.showQuickAccess = true
        legacy.capture.freezeScreen = false

        for hasDestination in [true, false] {
            let resolved = ResolvedCaptureOptions.resolve(shortcut: legacy, settings: settings, hasUploadDestination: hasDestination)
            #expect(resolved.annotate == .inPlace)
            #expect(!resolved.uploads && !resolved.explicitlyUploads && !resolved.copies && !resolved.saves)
            #expect(!resolved.pins && !resolved.showsQuickAccess)
        }
        legacy.pruneInapplicableOverrides()
        var onlyInPlace = CustomCaptureShortcut.AfterCaptureOverrides()
        onlyInPlace.annotate = .inPlace
        #expect(legacy.afterCapture == onlyInPlace)
        #expect(legacy.capture.freezeScreen == nil)
        legacy.mode = .window
        legacy.afterCapture.upload = true
        legacy.pruneInapplicableOverrides()
        #expect(legacy.afterCapture.annotate == .editor && legacy.afterCapture.upload == nil)
    }

    @Test func runPresetAcceptsAnIDOrAPercentDecodedName() throws {
        let id = UUID()
        let byID = try #require(URL(string: "ohmyshot://RUN-PRESET?ID=\(id.uuidString)"))
        #expect(AutomationURLParser.parseAction(byID, scheme: "ohmyshot") == .success(.runPreset(.id(id))))
        let byName = try #require(URL(string: "ohmyshot://custom-shortcut?name=%20QA%20%26%20OCR%20%2B%201%20"))
        #expect(AutomationURLParser.parseAction(byName, scheme: "ohmyshot") == .success(.runPreset(.name("QA & OCR + 1"))))
        #expect(AutomationURLParser.parseAction(byName, scheme: "another") == .failure(.wrongScheme("ohmyshot")))
        let original = try #require(URL(string: "ohmyshot://capture-area?action=pin"))
        #expect(AutomationURLParser.parseAction(original, scheme: "ohmyshot") == .success(.command(.captureArea(.init(), action: .pin))))
    }

    @Test func runPresetRejectsInvalidOrAmbiguousSelectors() throws {
        let id = UUID().uuidString
        let cases: [(String, AutomationURLError)] = [
            ("", .missingParameter("id or name")), ("?id=", .invalidParameter(name: "id", value: "")),
            ("?id=not-a-uuid", .invalidParameter(name: "id", value: "not-a-uuid")),
            ("?name=%20", .invalidParameter(name: "name", value: " ")),
            ("?id=\(id)&name=other", .invalidParameter(name: "name", value: "other")),
            ("?name=first&NAME=second", .invalidParameter(name: "name", value: "second"))
        ]
        for (query, error) in cases {
            let url = try #require(URL(string: "ohmyshot://run-preset" + query))
            #expect(AutomationURLParser.parseAction(url, scheme: "ohmyshot") == .failure(error))
        }
    }

    @Test func pendingOnboardingDefersBothFreshAndUpgradedBuilds() {
        for previous in [nil, "2", "10", "11"] as [String?] {
            #expect(!ReleaseNotes.shouldShow(previousBuild: previous, currentBuild: "10", onboardingPending: true))
        }
        #expect(ReleaseNotes.shouldShow(previousBuild: "2", currentBuild: "10", onboardingPending: false))
        #expect(!ReleaseNotes.shouldShow(previousBuild: "10", currentBuild: "10"))
    }
}
