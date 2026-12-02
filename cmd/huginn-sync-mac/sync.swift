// huginn-sync-mac: one-way push of every Calendar.app calendar to a huginn server.
// Reads events via EventKit (local, iCloud, Google, Exchange — whatever Calendar.app has),
// merges them into ONE snapshot and pushes it into the existing huginn calendar named
// HUGINN_TARGET (looked up via GET /api/sync/calendars, then PUT /api/sync/calendars/:id).
// Config via env: HUGINN_URL, HUGINN_TOKEN (app password from Settings → Devices),
// optional HUGINN_TARGET (name of an existing huginn calendar, default "Mac"),
// HUGINN_TITLE (default "{org}: {title}"), HUGINN_DESC (default
// "{description}\n\n---\nFrom: {cal} ({account})"; literal \n becomes a newline),
// placeholders: {cal} {org} {account} {title} {description} {location} {organizer} {url},
// HUGINN_PAST_DAYS (default 1), HUGINN_FUTURE_DAYS (default 14),
// HUGINN_CALENDARS (comma-separated Calendar.app names to sync, default all),
// HUGINN_SKIP (comma-separated title fragments; matching events are skipped, case-insensitive).
import EventKit
import Foundation

func env(_ k: String, _ def: String = "") -> String { ProcessInfo.processInfo.environment[k] ?? def }
func fail(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }

guard let base = URL(string: env("HUGINN_URL")), !env("HUGINN_TOKEN").isEmpty else {
    fail("set HUGINN_URL and HUGINN_TOKEN")
}
let token = env("HUGINN_TOKEN")
let pastDays = Double(env("HUGINN_PAST_DAYS", "1"))!
let futureDays = Double(env("HUGINN_FUTURE_DAYS", "14"))!
let target = env("HUGINN_TARGET", "Mac")
func list(_ k: String) -> [String] {
    env(k).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}
let only = Set(list("HUGINN_CALENDARS"))
let skip = list("HUGINN_SKIP")
let titleTpl = env("HUGINN_TITLE", "{org}: {title}").replacingOccurrences(of: "\\n", with: "\n")
let descTpl = env("HUGINN_DESC", "{description}\\n\\n---\\nFrom: {cal} ({account})").replacingOccurrences(of: "\\n", with: "\n")

let store = EKEventStore()
let sem = DispatchSemaphore(value: 0)
var granted = false
if #available(macOS 14, *) {
    store.requestFullAccessToEvents { ok, _ in granted = ok; sem.signal() }
} else {
    store.requestAccess(to: .event) { ok, _ in granted = ok; sem.signal() }
}
sem.wait()
if !granted { fail("calendar access denied — allow it in System Settings → Privacy & Security → Calendars") }

let iso = ISO8601DateFormatter()
iso.formatOptions = [.withInternetDateTime]
let from = Date().addingTimeInterval(-pastDays * 86400)
let to = Date().addingTimeInterval(futureDays * 86400)

// All-day events: huginn stores them as UTC-midnight dates with an exclusive end
// (RFC 5545). EventKit gives local midnights, which land a day early east of UTC.
let localCal = Calendar.current
var utcCal = Calendar(identifier: .gregorian)
utcCal.timeZone = TimeZone(identifier: "UTC")!
func utcDay(_ d: Date, plus days: Int = 0) -> Date {
    let ymd = localCal.dateComponents([.year, .month, .day], from: d)
    return utcCal.date(byAdding: .day, value: days, to: utcCal.date(from: ymd)!)!
}
func allDayRange(_ e: EKEvent) -> (Date, Date) {
    let start = utcDay(e.startDate)
    // -1s then +1 day: works whether EventKit ends at 23:59:59 or next midnight.
    let end = utcDay(e.endDate.addingTimeInterval(-1), plus: 1)
    return (start, max(end, utcCal.date(byAdding: .day, value: 1, to: start)!))
}

// ponytail: recurring series are sent as expanded occurrences (uid = seriesUID_start),
// not as RRULE masters. Edited/deleted single occurrences come for free; cost is one
// row per occurrence in the window. Send RRULE masters if row count ever matters.
// org: "dumitru@uw.co.uk" -> "uw"; calendars not named after an email keep their name.
func org(_ name: String) -> String {
    guard let at = name.firstIndex(of: "@") else { return name }
    return String(name[name.index(after: at)...].split(separator: ".").first ?? Substring(name))
}

func render(_ t: String, _ v: [String: String]) -> String {
    v.reduce(t) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
}

func snapshot() -> [String: Any] {
    var events: [[String: Any]] = []
    let all = store.calendars(for: .event)
    for name in only.subtracting(all.map { $0.title }) {
        FileHandle.standardError.write("warning: no Calendar.app calendar named \"\(name)\"\n".data(using: .utf8)!)
    }
    for cal in all where only.isEmpty || only.contains(cal.title) {
        let pred = store.predicateForEvents(withStart: from, end: to, calendars: [cal])
        events += store.events(matching: pred).filter { e in
            !skip.contains { (e.title ?? "").localizedCaseInsensitiveContains($0) }
        }.map { e in
            let seriesUID = e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? UUID().uuidString
            let (start, end) = e.isAllDay ? allDayRange(e) : (e.startDate!, e.endDate!)
            let uid = e.hasRecurrenceRules || e.isDetached ? "\(seriesUID)_\(Int(e.startDate.timeIntervalSince1970))" : seriesUID
            let v = ["cal": cal.title, "org": org(cal.title), "account": cal.source.title, "title": e.title ?? "", "description": e.notes ?? "",
                     "location": e.location ?? "", "organizer": e.organizer?.name ?? "", "url": e.url?.absoluteString ?? ""]
            return [
                "uid": "\(cal.calendarIdentifier)/\(uid)",
                "title": render(titleTpl, v),
                "description": render(descTpl, v).trimmingCharacters(in: .whitespacesAndNewlines),
                "location": e.location ?? "",
                "start": iso.string(from: start),
                "end": iso.string(from: end),
                "all_day": e.isAllDay,
            ]
        }
    }
    return ["events": events,
            "from": iso.string(from: from), "to": iso.string(from: to)]
}

func request(_ method: String, _ url: URL, _ body: [String: Any]? = nil) -> (Int, Data) {
    var req = URLRequest(url: url)
    req.httpMethod = method
    req.setValue("Basic " + Data("sync:\(token)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
    if let body = body {
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try! JSONSerialization.data(withJSONObject: body)
    }
    var out = (0, Data())
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: req) { data, resp, err in
        out = ((resp as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data((err?.localizedDescription ?? "").utf8))
        done.signal()
    }.resume()
    done.wait()
    return out
}

// Like a CalDAV client: list the user's huginn calendars and pick HUGINN_TARGET by name.
// It never creates one; create the calendar in huginn first.
let calendarsURL = base.appendingPathComponent("api/sync/calendars")
let (listCode, listData) = request("GET", calendarsURL)
guard listCode == 200, let cals = try? JSONSerialization.jsonObject(with: listData) as? [[String: String]] else {
    fail("list calendars: \(listCode) \(String(decoding: listData, as: UTF8.self))")
}
let matches = cals.filter { $0["name"] == target }
guard matches.count == 1, let calID = matches[0]["id"] else {
    fail("need exactly one huginn calendar named \"\(target)\", found \(matches.count); you can edit: \(cals.compactMap { $0["name"] }.joined(separator: ", "))")
}

let (code, data) = request("PUT", calendarsURL.appendingPathComponent(calID), snapshot())
print("\(target): \(code) \(String(decoding: data, as: UTF8.self))")
if code != 200 { exit(1) }
