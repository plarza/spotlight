import AppKit
import EventKit
import SwiftUI

/// What is coming up: an event or a reminder, as it's shown.
nonisolated struct Coming: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case event, reminder }
    let id: String, kind: Kind
    var title: String, start: Date?, end: Date?
    var isAllDay = false
    var place: String?, calendar = "", color = RGB(red: 0.5, green: 0.5, blue: 0.5)
    /// The call to join.
    var call: URL?
    struct RGB: Hashable, Sendable { let red, green, blue: Double }
}

/// Apple's Calendar and Reminders, through EventKit: whatever accounts macOS has. Asked for only once something is to be put there.
actor Agenda {
    static let shared = Agenda()
    private let store = EKEventStore()

    enum Problem: Error { case denied(Appointment.Kind), failed(String) }

    nonisolated static func mayUse(_ kind: Appointment.Kind) -> Bool { Store.isInstalled && EKEventStore.authorizationStatus(for: kind == .event ? .event : .reminder) == .fullAccess }

    private func ask(_ kind: Appointment.Kind) async throws {
        // Only the installed app has a calendar: a test copy would write in yours.
        guard Store.isInstalled else { throw Problem.failed("A test copy has no calendar") }
        if Self.mayUse(kind) { return }
        let isGiven = (try? await kind == .event ? store.requestFullAccessToEvents() : store.requestFullAccessToReminders()) ?? false
        guard isGiven else { throw Problem.denied(kind) }
        store.reset()
    }

    /// Saved where new ones go. The answer is what takes it back.
    func add(_ plan: Appointment) async throws -> (id: String, calendar: String) {
        try await ask(plan.kind)
        do {
            switch plan.kind {
            case .event:
                let event = EKEvent(eventStore: store)
                event.title = plan.title; event.location = plan.place
                event.startDate = plan.start ?? .now; event.endDate = plan.end ?? plan.start ?? .now; event.isAllDay = plan.isAllDay
                event.calendar = store.defaultCalendarForNewEvents
                guard event.calendar != nil else { throw Problem.failed("There’s no calendar to add to") }
                if let every = plan.every { event.addRecurrenceRule(Self.rule(every)) }
                try store.save(event, span: .futureEvents)
                return (event.eventIdentifier ?? "", event.calendar.title)
            case .reminder:
                let reminder = EKReminder(eventStore: store)
                reminder.title = plan.title
                reminder.calendar = store.defaultCalendarForNewReminders()
                guard reminder.calendar != nil else { throw Problem.failed("There’s no list to add to") }
                if let start = plan.start {
                    reminder.dueDateComponents = Calendar.current.dateComponents(plan.isAllDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute], from: start)
                    if !plan.isAllDay { reminder.addAlarm(EKAlarm(absoluteDate: start)) }
                }
                if let every = plan.every { reminder.addRecurrenceRule(Self.rule(every)) }
                try store.save(reminder, commit: true)
                return (reminder.calendarItemIdentifier, reminder.calendar.title)
            }
        } catch let problem as Problem { throw problem } catch { throw Problem.failed(error.localizedDescription) }
    }

    func remove(_ id: String, _ kind: Appointment.Kind) {
        guard Self.mayUse(kind) else { return }
        if kind == .event { if let event = store.event(withIdentifier: id) { try? store.remove(event, span: .futureEvents) } } else if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder { try? store.remove(reminder, commit: true) }
    }

    func complete(_ id: String) {
        guard Self.mayUse(.reminder), let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        reminder.isCompleted = true
        try? store.save(reminder, commit: true)
    }

    private static func rule(_ every: Appointment.Every) -> EKRecurrenceRule {
        switch every {
        case .day(let n): EKRecurrenceRule(recurrenceWith: .daily, interval: n, end: nil)
        case .weekdays: EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, daysOfTheWeek: (2...6).compactMap { EKWeekday(rawValue: $0) }.map { EKRecurrenceDayOfWeek($0) }, daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
        case .week(let n, _): EKRecurrenceRule(recurrenceWith: .weekly, interval: n, end: nil)
        case .month(let n): EKRecurrenceRule(recurrenceWith: .monthly, interval: n, end: nil)
        case .year: EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)
        }
    }

    /// What is at the same time already.
    func clashes(_ plan: Appointment) -> [String] {
        guard plan.kind == .event, !plan.isAllDay, let start = plan.start, let end = plan.end, Self.mayUse(.event) else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).filter { !$0.isAllDay && $0.endDate > start && $0.startDate < end && $0.status != .canceled }.compactMap(\.title)
    }

    /// The next days, with what is due and what is overdue, in order.
    func coming(days: Int) async -> [Coming] {
        var all: [Coming] = []
        let now = Date.now, until = Calendar.current.startOfDay(for: now).addingTimeInterval(Double(days) * 86400)
        if Self.mayUse(.event) {
            all += store.events(matching: store.predicateForEvents(withStart: now, end: until, calendars: nil)).filter { $0.status != .canceled }.map { event in
                Coming(id: event.eventIdentifier ?? UUID().uuidString, kind: .event, title: event.title ?? "Event", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay, place: event.location?.trimmed.nonEmpty, calendar: event.calendar?.title ?? "", color: Self.color(event.calendar), call: Self.call([event.url?.absoluteString, event.location, event.notes]))
            }
        }
        if Self.mayUse(.reminder) {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: until, calendars: nil)
            all += await withCheckedContinuation { done in
                store.fetchReminders(matching: predicate) { found in
                    done.resume(returning: (found ?? []).map { one in
                        Coming(id: one.calendarItemIdentifier, kind: .reminder, title: one.title ?? "Reminder", start: one.dueDateComponents.flatMap { Calendar.current.date(from: $0) }, end: nil, isAllDay: one.dueDateComponents?.hour == nil, calendar: one.calendar?.title ?? "", color: Self.color(one.calendar))
                    })
                }
            }
        }
        return all.sorted { ($0.start ?? .distantFuture, $0.title) < ($1.start ?? .distantFuture, $1.title) }
    }

    private static func color(_ calendar: EKCalendar?) -> Coming.RGB {
        guard let c = calendar?.color.usingColorSpace(.sRGB) else { return .init(red: 0.5, green: 0.5, blue: 0.5) }
        return .init(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
    }

    nonisolated static func call(_ texts: [String?]) -> URL? {
        for text in texts.compactMap(\.self) {
            if let found = text.range(of: #"https://(?:[\w-]+\.)?(?:zoom\.us/(?:j|my|w)/|meet\.google\.com/[a-z]|teams\.(?:microsoft|live)\.com/(?:l/meetup-join|meet)/|[\w-]+\.webex\.com/|webex\.com/|facetime\.apple\.com/join|whereby\.com/|meet\.jit\.si/|proton\.me/meet|meet\.proton\.me/)[^\s<>"')]*"#, options: [.regularExpression, .caseInsensitive]) { return URL(string: String(text[found])) }
        }
        return nil
    }
}

/// The next days, kept so the launcher has them as it opens.
@Observable final class Upcoming {
    static let shared = Upcoming()
    private(set) var all: [Coming] = []
    @ObservationIgnored private var watch: NSObjectProtocol?

    func look() {
        guard Pref.agenda.value, Agenda.mayUse(.event) || Agenda.mayUse(.reminder) else { return }
        if watch == nil { watch = NotificationCenter.default.observe(.EKEventStoreChanged) { [weak self] _ in self?.look() } }
        Task { let found = await Agenda.shared.coming(days: 14); if found != all { all = found } }
    }

    /// The one about to start, or just begun.
    var next: Coming? { all.first { one in one.kind == .event && !one.isAllDay && one.start.map { $0.timeIntervalSinceNow < 1800 && $0.timeIntervalSinceNow > -900 } == true } }
}
