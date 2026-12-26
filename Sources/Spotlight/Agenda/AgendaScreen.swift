import AppKit
import AzaSystem
import Carbon.HIToolbox
import SwiftUI

/// The next two weeks by day: what is on and what is due.
final class AgendaScreen: Screen {
    let title = "Upcoming", placeholder = "Search upcoming", symbol = "calendar"

    init() { Upcoming.shared.look() }

    func results(for query: String, filter: String?) -> [ResultSection] {
        guard Agenda.mayUse(.event) || Agenda.mayUse(.reminder) else {
            return [ResultSection(title: nil, items: [Items.note("Type something like “lunch with Sam friday 1pm” to get started", symbol: "calendar")])]
        }
        let typed = query.trimmed, today = Calendar.current.startOfDay(for: .now)
        var sections: [ResultSection] = []
        for one in Upcoming.shared.all where typed.isEmpty || one.title.localizedCaseInsensitiveContains(typed) || one.place?.localizedCaseInsensitiveContains(typed) == true {
            let title = one.start.map { $0 < today && one.kind == .reminder ? "Overdue" : Items.ahead($0) } ?? "No date"
            if sections.last?.title != title { sections.append(ResultSection(title: title, items: [])) }
            sections[sections.count - 1].items.append(Items.coming(one))
        }
        return sections.isEmpty ? [ResultSection(title: nil, items: [Items.note(typed.isEmpty ? "Nothing in the next two weeks" : "No results", symbol: "calendar")])] : sections
    }
}

extension Items {
    /// "Today", "Tomorrow", "Friday", "Friday 15 January".
    static func ahead(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) || date < .now && calendar.isDateInYesterday(date) { return calendar.isDateInToday(date) ? "Today" : "Yesterday" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        if date.timeIntervalSinceNow < 6 * 86400, date > .now { return date.formatted(.dateTime.weekday(.wide)) }
        let isNear = calendar.isDate(date, equalTo: .now, toGranularity: .year) || date.timeIntervalSinceNow < 180 * 86400
        return date.formatted(isNear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.weekday(.wide).day().month(.wide).year())
    }

    static func hours(_ start: Date?, _ end: Date?, _ isAllDay: Bool) -> String {
        guard let start else { return "" }
        if isAllDay { return "All day" }
        let from = start.formatted(date: .omitted, time: .shortened)
        return end.map { $0 > start ? from + " – " + $0.formatted(date: .omitted, time: .shortened) : from } ?? from
    }

    /// Something that is in the calendar.
    static func coming(_ one: Coming, isNext: Bool = false) -> Item {
        var actions: [LauncherAction] = []
        if let call = one.call { actions.append(LauncherAction("Join call", symbol: "video") { NSWorkspace.shared.open(call); return .close }) }
        if one.kind == .reminder { actions.append(LauncherAction("Mark as done", symbol: "checkmark.circle") { Task { await Agenda.shared.complete(one.id); Upcoming.shared.look() }; return .refresh }) }
        actions.append(LauncherAction(one.kind == .event ? "Open Calendar" : "Open Reminders", symbol: one.kind == .event ? "calendar" : "checklist", key: actions.isEmpty ? nil : .command(kVK_ANSI_O)) { show(one.kind == .event ? .event : .reminder, one.start); return .close })
        if let place = one.place, one.call == nil, let asked = place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let url = URL(string: "maps://?q=" + asked) {
            actions.append(LauncherAction("Show in Maps", symbol: "map") { NSWorkspace.shared.open(url); return .close })
        }
        actions += [
            LauncherAction("Copy", symbol: "doc.on.doc", key: .command(kVK_ANSI_C, .shift)) { Paste.copy([one.title, one.start.map { ahead($0) }, hours(one.start, one.end, one.isAllDay).nonEmpty, one.place].compactMap(\.self).joined(separator: ", ")); return .close },
            LauncherAction("Delete", symbol: "trash", key: .command(kVK_Delete), destructive: true) {
                .push(AskScreen(title: "Delete “\(one.title)”?", yes: "Delete", symbol: "trash") { Task { await Agenda.shared.remove(one.id, one.kind == .event ? .event : .reminder); Upcoming.shared.look() } })
            },
        ]
        var details = [hours(one.start, one.end, one.isAllDay), one.place ?? "", one.calendar].filter { !$0.isEmpty }
        if isNext, let start = one.start { let minutes = Int((start.timeIntervalSinceNow / 60).rounded(.up)); details[0] = minutes > 1 ? "In \(minutes) minutes" : minutes == 1 ? "In a minute" : "Started at " + start.formatted(date: .omitted, time: .shortened) }
        return Item(id: "coming:" + one.id, title: one.title, subtitle: details.joined(separator: " · "), icon: .tile(one.kind == .event ? "calendar" : "checklist", NSColor(srgbRed: one.color.red, green: one.color.green, blue: one.color.blue, alpha: 1)), accessory: one.call == nil ? "" : "Join", actions: actions, learns: false)
    }

    private static func show(_ kind: Appointment.Kind, _ date: Date?) {
        if kind == .event, let date { NSWorkspace.shared.open(URL(string: "ical://ekevent?date=\(Int(date.timeIntervalSinceReferenceDate))") ?? URL(string: "ical://")!) } else { AppCatalog.open("/System/Applications/Reminders.app") }
    }

    /// What was typed, read as an event or a reminder, to add.
    static func appointment(_ plan: Appointment, clashes: [String]) -> Item {
        var other = plan
        other.kind = plan.kind == .event ? .reminder : .event
        if other.kind == .event, let start = other.start, !other.isAllDay { other.end = start.addingTimeInterval(3600) }
        var actions = [LauncherAction(plan.kind == .event ? "Add to Calendar" : "Add reminder", symbol: plan.kind == .event ? "calendar.badge.plus" : "checklist") { add(plan); return .close }]
        if other.kind == .reminder || other.start != nil { actions.append(LauncherAction(other.kind == .event ? "Add to Calendar instead" : "Add as a reminder instead", symbol: "arrow.left.arrow.right", key: .command(kVK_Return)) { add(other); return .close }) }
        return Item(id: "appointment:" + plan.title, title: plan.title, actions: actions, learns: false, rich: AppointmentRow(plan: plan, clashes: clashes))
    }

    private static func add(_ plan: Appointment) {
        Task {
            do {
                let made = try await Agenda.shared.add(plan)
                Upcoming.shared.look()
                let when = plan.start.map { ahead($0) + (plan.isAllDay ? "" : ", " + $0.formatted(date: .omitted, time: .shortened)) }
                Added.shared.last = (made.id, plan.kind, plan.title)
                Toast.show(["Added to \(made.calendar)", when].compactMap(\.self).joined(separator: " · "), symbol: plan.kind == .event ? "calendar.badge.checkmark" : "checkmark.circle")
            } catch Agenda.Problem.denied(let kind) {
                Toast.show("Allow \(kind == .event ? "Calendars" : "Reminders") in System Settings ▸ Privacy & Security", symbol: "lock")
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(kind == .event ? "Calendars" : "Reminders")") { NSWorkspace.shared.open(url) }
            } catch Agenda.Problem.failed(let why) { Toast.show(why, symbol: "exclamationmark.triangle") } catch { Toast.show("Couldn’t add it", symbol: "exclamationmark.triangle") }
        }
    }
}

/// The last thing added, to take back.
final class Added {
    static let shared = Added()
    var last: (id: String, kind: Appointment.Kind, title: String)?
    func undo() {
        guard let last else { return Toast.show("Nothing to undo", symbol: "arrow.uturn.backward") }
        self.last = nil
        Task { await Agenda.shared.remove(last.id, last.kind); Upcoming.shared.look(); Toast.show("“\(last.title)” removed", symbol: "arrow.uturn.backward") }
    }
}

/// An event or a reminder about to be made: what, when and where, so a wrong guess is seen before ↩.
nonisolated struct AppointmentRow: RichRow {
    let plan: Appointment, clashes: [String]

    var spoken: String { ([plan.kind == .event ? "New event" : "New reminder", plan.title] + [when, plan.place].compactMap(\.self)).joined(separator: ", ") }

    private var when: String? {
        guard let start = plan.start else { return nil }
        return MainActor.assumeIsolated { [Items.ahead(start), plan.isAllDay ? nil : Items.hours(start, plan.end, false), every].compactMap(\.self).joined(separator: " · ") }
    }
    private var every: String? {
        switch plan.every {
        case nil: nil
        case .weekdays: "Every weekday"
        case .day(let n): n == 1 ? "Every day" : "Every \(n) days"
        case .week(let n, _): n == 1 ? "Every week" : "Every \(n) weeks"
        case .month(let n): n == 1 ? "Every month" : "Every \(n) months"
        case .year: "Every year"
        }
    }

    @MainActor var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconView(icon: .file(plan.kind == .event ? Items.Apps.calendar : "/System/Applications/Reminders.app"), size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(plan.title).font(.system(size: 22, weight: .semibold)).lineLimit(2)  // aza: an answer, set large
                Text([when ?? "No date", plan.place].compactMap(\.self).joined(separator: " · ")).type(.detail).foregroundStyle(.primary.opacity(0.7))
                if !clashes.isEmpty { Label("At the same time as " + ListFormatter.localizedString(byJoining: Array(clashes.prefix(2))), systemImage: "exclamationmark.circle").type(.note).foregroundStyle(Color.warn) }
            }
            Spacer(minLength: 8)
            Text(plan.kind == .event ? "New event" : "New reminder").type(.note).foregroundStyle(.primary.opacity(0.7)).fixedSize().padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: Corner.small, style: .continuous).fill(.primary.opacity(0.06)))
        }
        .padding(.vertical, 12)
    }
}
