import Foundation

/// The invitation to support OhMyShot's development by donating to MMFoundation on Open Collective,
/// shown only after the person has used the app for a while, and never while work is in progress.
///
/// Unlike the one-time community invitation, a person may postpone this prompt ("Not Now" or closing
/// the window), which snoozes it for a month and requires additional captures before asking again.
/// Clicking "Donate" or "Don't Ask Again" dismisses it permanently. Settings › About and the menu bar
/// keep permanent Donate links.
@MainActor
public final class DonationInvite {
    /// MMFoundation's Open Collective page for supporting OhMyShot.
    public static let openCollective = URL(string: "https://opencollective.com/mmfoundation")!

    /// Captures kept, screenshots and recordings alike, before the donation prompt may first appear.
    public static let capturesNeeded = 20
    /// Distinct calendar days those captures must span before the first prompt.
    public static let daysNeeded = 5
    /// Days to wait after the prompt is snoozed ("Not Now" or closed without choosing).
    public static let snoozeDays = 30
    /// Additional captures required after a snooze so returning after a break doesn't prompt immediately.
    public static let capturesAfterSnooze = 10

    private let defaults: UserDefaults

    /// Launches since the donation prompt began counting.
    public private(set) var launches: Int
    /// Captures kept since counting began.
    public private(set) var captures: Int
    /// Distinct calendar days on which a capture was kept.
    public private(set) var days: Int
    /// When the last capture was kept, to tell whether the next falls on a new calendar day.
    private var lastCapture: Date?
    /// Earliest date the prompt may appear again after being snoozed.
    public private(set) var snoozedUntil: Date?
    /// Total captures at the moment of the last snooze.
    private var capturesAtSnooze: Int
    /// Whether the prompt has been permanently dismissed (donated or "Don't Ask Again").
    public private(set) var isDismissed: Bool

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        launches = defaults.integer(forKey: Key.launches)
        captures = defaults.integer(forKey: Key.captures)
        days = defaults.integer(forKey: Key.days)
        lastCapture = defaults.object(forKey: Key.lastCapture) as? Date
        snoozedUntil = defaults.object(forKey: Key.snoozedUntil) as? Date
        capturesAtSnooze = defaults.integer(forKey: Key.capturesAtSnooze)
        isDismissed = defaults.bool(forKey: Key.dismissed)
    }

    /// The app has launched.
    public func launched() {
        guard !isDismissed else { return }
        launches += 1
        defaults.set(launches, forKey: Key.launches)
    }

    /// A capture was kept in the history at `date`.
    public func captureKept(at date: Date = .now, calendar: Calendar = .current) {
        guard !isDismissed else { return }
        captures += 1
        defaults.set(captures, forKey: Key.captures)
        if lastCapture.map({ !calendar.isDate($0, inSameDayAs: date) }) ?? true {
            days += 1
            defaults.set(days, forKey: Key.days)
        }
        lastCapture = date
        defaults.set(date, forKey: Key.lastCapture)
    }

    /// Whether the donation prompt may appear now: not permanently dismissed, nothing in progress,
    /// enough usage across enough days, and past any snooze cooldown with renewed usage.
    public func mayAppear(busy: Bool, now: Date = .now) -> Bool {
        guard !isDismissed, !busy else { return false }
        guard captures >= Self.capturesNeeded, days >= Self.daysNeeded else { return false }
        // Wait for a subsequent launch, unless the menu-bar app stayed open continuously for a full week of active days.
        guard launches >= 2 || days >= Self.daysNeeded + 2 else { return false }
        if let snoozedUntil {
            guard now >= snoozedUntil, captures >= capturesAtSnooze + Self.capturesAfterSnooze else {
                return false
            }
        }
        return true
    }

    /// Postpones the prompt for `snoozeDays` days and requires `capturesAfterSnooze` additional captures.
    public func snooze(from date: Date = .now, calendar: Calendar = .current) {
        guard !isDismissed else { return }
        let until = calendar.date(byAdding: .day, value: Self.snoozeDays, to: date)
            ?? date.addingTimeInterval(TimeInterval(Self.snoozeDays * 86_400))
        snoozedUntil = until
        capturesAtSnooze = captures
        defaults.set(until, forKey: Key.snoozedUntil)
        defaults.set(capturesAtSnooze, forKey: Key.capturesAtSnooze)
    }

    /// Permanently dismisses the prompt (user clicked Donate or Don't Ask Again).
    public func dismiss() {
        isDismissed = true
        snoozedUntil = nil
        defaults.set(true, forKey: Key.dismissed)
        defaults.removeObject(forKey: Key.snoozedUntil)
    }

    private enum Key {
        static let launches = "donationInviteLaunches"
        static let captures = "donationInviteCaptures"
        static let days = "donationInviteDays"
        static let lastCapture = "donationInviteLastCapture"
        static let snoozedUntil = "donationInviteSnoozedUntil"
        static let capturesAtSnooze = "donationInviteCapturesAtSnooze"
        static let dismissed = "donationInviteDismissed"
    }
}
