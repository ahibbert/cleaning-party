import Foundation
import UserNotifications

enum ReminderService {
    static let identifier = "cleaning-party-gentle-reminder"
    static let categoryIdentifier = "cleaning-party-reminder"
    static let snoozeDayAction = "cleaning-party-snooze-day"
    static let pauseWeekAction = "cleaning-party-pause-week"
    static let smallThingAction = "cleaning-party-small-thing"
    private static let scheduler = ReminderScheduleGate()
    /// Registers the reminder's actions once at launch: defer in the moment,
    /// in plain language, without a trip to Settings.
    static func registerCategory() {
        let snooze = UNNotificationAction(identifier: snoozeDayAction, title: "Snooze a day", options: [])
        let pause = UNNotificationAction(identifier: pauseWeekAction, title: "Pause for a week", options: [])
        let small = UNNotificationAction(identifier: smallThingAction, title: "One small thing", options: [.foreground])
        let category = UNNotificationCategory(identifier: categoryIdentifier, actions: [snooze, pause, small], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }
    /// A pause chosen from the notification itself is this phone's business:
    /// it lives in device-local defaults, never in the household snapshot.
    static func storedPause(_ defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: PartyLocalKeys.reminderPausedUntil) as? Date
    }
    static func setPause(until: Date?, _ defaults: UserDefaults = .standard) {
        if let until { defaults.set(until, forKey: PartyLocalKeys.reminderPausedUntil) }
        else { defaults.removeObject(forKey: PartyLocalKeys.reminderPausedUntil) }
    }
    static func schedule(settings: PartySettings, lastActivity: Date? = nil, now: Date = Date(), calendar: Calendar = .current, pausedUntil: Date? = nil) async throws -> Bool {
        try await scheduler.schedule(settings: settings, lastActivity: lastActivity, now: now, calendar: calendar, pausedUntil: pausedUntil)
    }
    static func nextDate(settings: PartySettings, lastActivity: Date, now: Date, calendar: Calendar = .current, pausedUntil: Date? = nil) -> Date? {
        guard let base = calendar.date(byAdding: .day, value: max(1, settings.reminderDays), to: lastActivity) else { return nil }
        let hour = min(23, max(0, settings.reminderHour)), minute = min(59, max(0, settings.reminderMinute))
        guard var candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) else { return nil }
        if let pausedUntil, candidate <= pausedUntil {
            candidate = calendar.nextDate(after: pausedUntil, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime, repeatedTimePolicy: .first) ?? candidate
        }
        if candidate > now { return candidate }
        return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }
}

private actor ReminderScheduleGate {
    private var generation = 0
    private var pending: Task<Bool, Error>?
    private static let optInAnchorKey = "party.local.reminderOptInAnchor"
    /// A stable opt-in anchor is used only before the first meaningful contribution.
    /// Settings saves never masquerade as household activity.
    func schedule(settings: PartySettings, lastActivity: Date?, now: Date, calendar: Calendar, pausedUntil: Date?) async throws -> Bool {
        generation += 1
        let requestGeneration = generation
        let previous = pending
        let request = Task {
            _ = await previous?.result
            guard generation == requestGeneration else { return true }
            return try await apply(settings: settings, lastActivity: lastActivity, now: now, calendar: calendar, pausedUntil: pausedUntil)
        }
        pending = request
        defer { if generation == requestGeneration { pending = nil } }
        return try await request.value
    }

    private func apply(settings: PartySettings, lastActivity: Date?, now: Date, calendar: Calendar, pausedUntil: Date?) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        guard settings.remindersEnabled else {
            center.removePendingNotificationRequests(withIdentifiers: [ReminderService.identifier])
            UserDefaults.standard.removeObject(forKey: Self.optInAnchorKey)
            return true
        }
        let defaults = UserDefaults.standard
        let anchor: Date
        if let lastActivity { anchor = lastActivity }
        else if let saved = defaults.object(forKey: Self.optInAnchorKey) as? Date { anchor = saved }
        else { defaults.set(now, forKey: Self.optInAnchorKey); anchor = now }
        guard let date = ReminderService.nextDate(settings: settings, lastActivity: anchor, now: now, calendar: calendar, pausedUntil: pausedUntil) else { return false }
        let soundEnabled = defaults.bool(forKey: PartyLocalKeys.reminderSound)
        let pending = await center.pendingNotificationRequests()
        if let existing = pending.first(where: { $0.identifier == ReminderService.identifier }),
           let trigger = existing.trigger as? UNCalendarNotificationTrigger,
           let existingDate = trigger.nextTriggerDate(), abs(existingDate.timeIntervalSince(date)) < 60,
           (existing.content.sound != nil) == soundEnabled,
           existing.content.categoryIdentifier == ReminderService.categoryIdentifier {
            return true
        }
        let permission = await center.notificationSettings()
        if permission.authorizationStatus == .notDetermined {
            let authorized = try await center.requestAuthorization(options: [.alert, .sound])
            guard authorized else {
                center.removePendingNotificationRequests(withIdentifiers: [ReminderService.identifier])
                return false
            }
        } else if permission.authorizationStatus == .denied {
            center.removePendingNotificationRequests(withIdentifiers: [ReminderService.identifier])
            return false
        }
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        components.timeZone = calendar.timeZone
        let content = UNMutableNotificationContent()
        content.title = "A little time for a little good"
        content.body = "If it feels good today, your next Cleaning Party is ready."
        content.categoryIdentifier = ReminderService.categoryIdentifier
        if soundEnabled { content.sound = .default }
        try await center.add(UNNotificationRequest(identifier: ReminderService.identifier, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
        return true
    }
}
