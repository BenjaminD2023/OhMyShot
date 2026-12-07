import Foundation
import Testing
@testable import OMSCore

@MainActor
struct DonationInviteTests {
    private func makeDefaults() throws -> (UserDefaults, () -> Void) {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func day(_ offset: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 2 + offset, hour: hour))!
    }

    private func keep(_ count: Int, onEachOf days: Int, startingAt startDay: Int = 0, in invite: DonationInvite) {
        for offset in 0..<days {
            for minute in 0..<count {
                invite.captureKept(at: day(startDay + offset).addingTimeInterval(TimeInterval(minute * 60)), calendar: calendar)
            }
        }
    }

    @Test func openCollectiveURLMatchesMMFoundation() {
        #expect(DonationInvite.openCollective.absoluteString == "https://opencollective.com/mmfoundation")
    }

    @Test func aNewInstallIsNotPrompted() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        #expect(!invite.mayAppear(busy: false, now: day(0)))
    }

    @Test func manyCapturesOnTooFewDaysAreNotEnough() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(10, onEachOf: 4, in: invite)
        #expect(invite.captures == 40 && invite.days == 4)
        #expect(!invite.mayAppear(busy: false, now: day(4)))
    }

    @Test func enoughDaysWithTooFewCapturesAreNotEnough() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(3, onEachOf: 5, in: invite)
        #expect(invite.captures == 15 && invite.days == 5)
        #expect(!invite.mayAppear(busy: false, now: day(5)))
        for minute in 0..<5 {
            invite.captureKept(at: day(4, hour: 18).addingTimeInterval(TimeInterval(minute * 60)), calendar: calendar)
        }
        #expect(invite.captures == 20)
        #expect(invite.mayAppear(busy: false, now: day(5)))
    }

    @Test func waitsForSecondLaunchOrContinuousWeekOfActiveDays() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        keep(4, onEachOf: 5, in: invite)
        #expect(invite.launches == 1 && invite.captures == 20 && invite.days == 5)
        // Only 1 launch and 5 days: wait for a relaunch or 2 more active days.
        #expect(!invite.mayAppear(busy: false, now: day(5)))
        // Menu-bar app left running continuously across 7 active days becomes eligible even on launch 1.
        keep(1, onEachOf: 2, startingAt: 5, in: invite)
        #expect(invite.days == 7)
        #expect(invite.mayAppear(busy: false, now: day(7)))
    }

    @Test func nothingInProgressIsInterrupted() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(4, onEachOf: 5, in: invite)
        #expect(!invite.mayAppear(busy: true, now: day(5)))
        #expect(invite.mayAppear(busy: false, now: day(5)))
    }

    @Test func snoozeWaitsForCooldownAndRenewedUsageAcrossLaunches() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(4, onEachOf: 5, in: invite)
        #expect(invite.mayAppear(busy: false, now: day(5)))

        invite.snooze(from: day(5), calendar: calendar)
        #expect(!invite.mayAppear(busy: false, now: day(5)))
        #expect(!invite.mayAppear(busy: false, now: day(34)))

        // Past 30 days without additional captures: still should not ambush on return.
        let reloaded = DonationInvite(defaults: defaults)
        reloaded.launched()
        #expect(!reloaded.mayAppear(busy: false, now: day(40)))

        // Nine additional captures aren't enough; the tenth makes it eligible again.
        for minute in 0..<9 {
            reloaded.captureKept(at: day(40).addingTimeInterval(TimeInterval(minute * 60)), calendar: calendar)
        }
        #expect(!reloaded.mayAppear(busy: false, now: day(41)))
        reloaded.captureKept(at: day(41), calendar: calendar)
        #expect(reloaded.mayAppear(busy: false, now: day(41)))
    }

    @Test func dismissedNeverAppearsAgainAndStopsCounting() throws {
        let (defaults, cleanUp) = try makeDefaults()
        defer { cleanUp() }
        let invite = DonationInvite(defaults: defaults)
        invite.launched()
        invite.launched()
        keep(4, onEachOf: 5, in: invite)
        #expect(invite.mayAppear(busy: false, now: day(5)))

        invite.dismiss()
        #expect(invite.isDismissed)
        #expect(!invite.mayAppear(busy: false, now: day(100)))

        let next = DonationInvite(defaults: defaults)
        next.launched()
        keep(10, onEachOf: 5, startingAt: 10, in: next)
        #expect(next.isDismissed)
        #expect(!next.mayAppear(busy: false, now: day(100)))
        #expect(next.launches == 2 && next.captures == 20)
    }
}
