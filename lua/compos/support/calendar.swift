// Run in the terminal's login session. The Compos daemon may run outside Aqua.
// Only the user's explicit connect command can enter the permission prompt.
import EventKit
import Foundation

func reply(_ payload: [String: Any]) -> Never {
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else { exit(1) }
    FileHandle.standardOutput.write(data)
    exit(0)
}

func granted() -> Bool {
    let current = EKEventStore.authorizationStatus(for: .event)
    if #available(macOS 14.0, *) { return current == .fullAccess }
    // Pre-Sonoma's authorized case has the same raw value as fullAccess.
    return current.rawValue == 3
}

func person(_ item: EKParticipant) -> [String: Any]? {
    if item.participantType == .room || item.participantType == .resource { return nil }
    var result: [String: Any] = ["self": item.isCurrentUser, "declined": item.participantStatus == .declined]
    if let name = item.name { result["name"] = name }
    if item.url.scheme?.lowercased() == "mailto" {
        result["email"] = String(item.url.absoluteString.dropFirst(7)).removingPercentEncoding
    }
    return result
}

let args = CommandLine.arguments
if args.count == 2 && args[1] == "status" { reply(["granted": granted()]) }
if args.count == 2 && args[1] == "connect" {
    if !granted() && EKEventStore.authorizationStatus(for: .event) == .notDetermined {
        let store = EKEventStore()
        if #available(macOS 14.0, *) {
            _ = try? await store.requestFullAccessToEvents()
        } else {
            _ = await withCheckedContinuation { done in
                store.requestAccess(to: .event) { ok, _ in done.resume(returning: ok) }
            }
        }
    }
    reply(["granted": granted()])
}

guard args.count == 4, args[1] == "events",
      let from = Int(args[2]), let to = Int(args[3]), from > 0, to > from, to - from <= 90 * 86400 else { exit(2) }
guard granted() else { reply(["granted": false]) }
let store = EKEventStore()
guard !store.calendars(for: .event).isEmpty else { reply(["granted": true, "empty": true]) }
let predicate = store.predicateForEvents(withStart: Date(timeIntervalSince1970: Double(from)),
                                         end: Date(timeIntervalSince1970: Double(to)), calendars: nil)
let events: [[String: Any]] = store.events(matching: predicate).compactMap { event in
    guard event.status != .canceled, let start = event.startDate, let end = event.endDate else { return nil }
    var row: [String: Any] = [
        "start": Int(start.timeIntervalSince1970), "finish": Int(end.timeIntervalSince1970),
        "all_day": event.isAllDay, "title": event.title ?? "", "location": event.location ?? "",
        "attendees": (event.attendees ?? []).compactMap(person),
    ]
    row["id"] = event.eventIdentifier
    row["uid"] = event.calendarItemExternalIdentifier
    row["url"] = event.url?.absoluteString
    row["organizer"] = event.organizer.flatMap(person)
    return row
}
reply(["granted": true, "events": events])
