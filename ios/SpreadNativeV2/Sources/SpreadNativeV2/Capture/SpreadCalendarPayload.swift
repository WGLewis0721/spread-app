import Foundation

/// A bounded preview of an iCalendar event. It does not choose a destination or write planner data.
struct SpreadCalendarEvent: Equatable {
    enum Timing: Equatable {
        case allDay(start: String, exclusiveEnd: String?)
        case timed(start: String, end: String?, zone: String?, seconds: Int?)
    }

    let uid: String
    let summary: String
    let timing: Timing
    let location: String?
    let description: String?
    let url: String?

    /// The canonical Notes block can receive this plain text after the user confirms an import.
    var notes: String {
        var lines: [String] = []
        switch timing {
        case let .allDay(start, exclusiveEnd):
            lines.append("All day: \(start)")
            if let exclusiveEnd { lines.append("Ends before: \(exclusiveEnd)") }
        case let .timed(start, end, zone, seconds):
            lines.append("Starts: \(start)")
            if let end { lines.append("Ends: \(end)") }
            if let zone { lines.append("Time zone: \(zone)") }
            else { lines.append("Time zone: Not specified (local time)") }
            if let seconds {
                let minutes = seconds / 60
                let remainder = seconds % 60
                lines.append("Duration: \(minutes) min" + (remainder == 0 ? "" : " \(remainder) sec"))
            }
        }
        if let location { lines.append("Location: \(location)") }
        if let url { lines.append("Event link: \(url)") }
        if let description { lines.append("\n\(description)") }
        return lines.joined(separator: "\n")
    }
}

enum SpreadCalendarPayloadError: Error, Equatable {
    case tooLarge, unsupported, malformed, missingIdentity, duplicateIdentity
    case unsupportedRecurrence, unsupportedTiming, cancelledEvent
}

enum SpreadCalendarPayload {
    static let byteLimit = 128 * 1024
    private static let lineLimit = 8 * 1024
    private static let eventLimit = 12
    private static let fieldLimit = 4 * 1024

    static func parse(_ data: Data) throws -> [SpreadCalendarEvent] {
        guard data.count <= byteLimit else { throw SpreadCalendarPayloadError.tooLarge }
        let lines = try unfold(data)
        guard lines.first?.uppercased() == "BEGIN:VCALENDAR" else {
            throw SpreadCalendarPayloadError.unsupported
        }
        guard lines.last?.uppercased() == "END:VCALENDAR" else { throw SpreadCalendarPayloadError.malformed }

        var path = ["VCALENDAR"]
        var fields: [String: Property] = [:]
        var events: [SpreadCalendarEvent] = []
        var identities: Set<String> = []
        var version: String?
        for line in lines.dropFirst().dropLast() {
            let property = try Property(line)
            switch property.name {
            case "BEGIN":
                let component = property.value.uppercased()
                guard path.count < 8, !component.isEmpty, component != "VCALENDAR",
                      component != "VEVENT" || path.count == 1 else {
                    throw SpreadCalendarPayloadError.malformed
                }
                path.append(component)
            case "END":
                guard path.count > 1, path.last == property.value.uppercased() else {
                    throw SpreadCalendarPayloadError.malformed
                }
                if path == ["VCALENDAR", "VEVENT"] {
                    guard events.count < eventLimit else { throw SpreadCalendarPayloadError.tooLarge }
                    let event = try makeEvent(fields)
                    guard identities.insert(event.uid).inserted else {
                        throw SpreadCalendarPayloadError.duplicateIdentity
                    }
                    events.append(event)
                    fields.removeAll()
                }
                path.removeLast()
            default:
                if path == ["VCALENDAR", "VEVENT"] {
                    try collect(property, into: &fields)
                } else if path.count == 1, property.name == "VERSION" {
                    guard version == nil else { throw SpreadCalendarPayloadError.malformed }
                    version = property.value
                }
            }
        }
        guard path.count == 1 else { throw SpreadCalendarPayloadError.malformed }
        guard version == "2.0", !events.isEmpty else { throw SpreadCalendarPayloadError.unsupported }
        return events
    }

    private static func collect(_ property: Property, into fields: inout [String: Property]) throws {
        switch property.name {
        case "RRULE", "RDATE", "EXDATE", "EXRULE", "RECURRENCE-ID":
            throw SpreadCalendarPayloadError.unsupportedRecurrence
        case "DURATION":
            // The probe supports explicit DTEND. It rejects duration forms until supported by the capture UI.
            throw SpreadCalendarPayloadError.unsupportedTiming
        case "UID", "SUMMARY", "DTSTART", "DTEND", "DESCRIPTION", "LOCATION", "URL", "STATUS":
            guard fields[property.name] == nil else { throw SpreadCalendarPayloadError.malformed }
            guard property.value.utf8.count <= fieldLimit else { throw SpreadCalendarPayloadError.tooLarge }
            fields[property.name] = property
        default:
            break
        }
    }

    // Unfold bytes before decoding UTF-8 because some exporters fold inside a multi-byte character.
    private static func unfold(_ data: Data) throws -> [String] {
        var bytes = Array(data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        var logical: [[UInt8]] = []
        for slice in bytes.split(separator: 10, omittingEmptySubsequences: false) {
            let line = slice.last == 13 ? slice.dropLast() : slice
            guard !line.contains(where: { $0 < 32 && $0 != 9 }) else {
                throw SpreadCalendarPayloadError.malformed
            }
            if line.first == 32 || line.first == 9 {
                guard !logical.isEmpty, !logical[logical.count - 1].isEmpty else {
                    throw SpreadCalendarPayloadError.malformed
                }
                guard logical[logical.count - 1].count + line.count - 1 <= lineLimit else {
                    throw SpreadCalendarPayloadError.tooLarge
                }
                logical[logical.count - 1].append(contentsOf: line.dropFirst())
            } else {
                guard logical.count < 1_024, line.count <= lineLimit else {
                    throw SpreadCalendarPayloadError.tooLarge
                }
                logical.append(Array(line))
            }
        }
        while logical.last?.isEmpty == true { logical.removeLast() }
        return try logical.map {
            guard let line = String(bytes: $0, encoding: .utf8) else {
                throw SpreadCalendarPayloadError.malformed
            }
            return line
        }
    }

    private static func makeEvent(_ fields: [String: Property]) throws -> SpreadCalendarEvent {
        guard let uid = fields["UID"]?.text, !uid.isEmpty, uid.utf8.count <= 512 else {
            throw SpreadCalendarPayloadError.missingIdentity
        }
        guard fields["STATUS"]?.value.uppercased() != "CANCELLED" else {
            throw SpreadCalendarPayloadError.cancelledEvent
        }
        guard let start = fields["DTSTART"] else { throw SpreadCalendarPayloadError.malformed }
        let first = try EventDate(start)
        let last = try fields["DTEND"].map(EventDate.init)
        let timing = try first.timing(ending: last)
        let singleLine = fields["SUMMARY"]?.text?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return SpreadCalendarEvent(
            uid: uid,
            summary: singleLine.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled event",
            timing: timing,
            location: fields["LOCATION"]?.text,
            description: fields["DESCRIPTION"]?.text,
            url: fields["URL"]?.value
        )
    }

    private struct Property {
        let name: String
        let parameters: [String: String]
        let value: String

        init(_ line: String) throws {
            var quoted = false
            guard let colon = line.firstIndex(where: { char in
                if char == "\"" { quoted.toggle() }
                return char == ":" && !quoted
            }) else { throw SpreadCalendarPayloadError.malformed }
            let header = line[..<colon]
            let parts = header.split(separator: ";", omittingEmptySubsequences: false)
            guard let name = parts.first, !name.isEmpty else { throw SpreadCalendarPayloadError.malformed }
            self.name = name.uppercased()
            value = String(line[line.index(after: colon)...])

            // The preview only needs date parameters. Other properties can carry quoted parameters with semicolons.
            var parameters: [String: String] = [:]
            if self.name == "DTSTART" || self.name == "DTEND" {
                for parameter in parts.dropFirst() {
                    let pair = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    guard pair.count == 2, !pair[1].isEmpty else { throw SpreadCalendarPayloadError.malformed }
                    let key = pair[0].uppercased()
                    guard parameters[key] == nil else { throw SpreadCalendarPayloadError.malformed }
                    parameters[key] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
            self.parameters = parameters
        }

        var text: String? {
            var output = ""
            var escaped = false
            for char in value {
                if escaped {
                    switch char {
                    case "n", "N": output.append("\n")
                    case "\\", ",", ";": output.append(char)
                    default:
                        output.append("\\")
                        output.append(char)
                    }
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else {
                    output.append(char)
                }
            }
            if escaped { output.append("\\") }
            let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return result.isEmpty ? nil : result
        }
    }

    private struct EventDate {
        let date: Date
        let display: String
        let zone: String?
        let isDay: Bool

        init(_ property: Property) throws {
            let raw = property.value
            let type = property.parameters["VALUE"]?.uppercased()
            let tzid = property.parameters["TZID"]
            let utc = raw.hasSuffix("Z")
            isDay = type == "DATE"
            guard isDay || type == nil || type == "DATE-TIME",
                  !isDay || (tzid == nil && !utc),
                  !utc || tzid == nil else { throw SpreadCalendarPayloadError.unsupportedTiming }

            var calendar = Calendar(identifier: .gregorian)
            if let tzid {
                guard let timeZone = TimeZone(identifier: tzid) else {
                    throw SpreadCalendarPayloadError.unsupportedTiming
                }
                calendar.timeZone = timeZone
            } else {
                calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            }
            zone = utc ? "UTC" : tzid
            let digits = Array(utc ? raw.dropLast() : raw[...])
            guard digits.count == (isDay ? 8 : 15), isDay || digits[8] == "T" else {
                throw SpreadCalendarPayloadError.malformed
            }
            func number(_ range: Range<Int>) -> Int? {
                let value = String(digits[range])
                guard value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return Int(value)
            }
            let values = DateComponents(
                year: number(0..<4), month: number(4..<6), day: number(6..<8),
                hour: isDay ? 0 : number(9..<11), minute: isDay ? 0 : number(11..<13),
                second: isDay ? 0 : number(13..<15)
            )
            let units: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            guard let year = values.year, year > 0,
                  let date = calendar.date(from: values) else {
                throw SpreadCalendarPayloadError.unsupportedTiming
            }
            let resolved = calendar.dateComponents(units, from: date)
            guard units.allSatisfy({ values.value(for: $0) != nil && values.value(for: $0) == resolved.value(for: $0) }) else {
                throw SpreadCalendarPayloadError.unsupportedTiming
            }
            self.date = date
            let day = "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6..<8]))"
            display = isDay ? day : "\(day) \(String(digits[9..<11])):\(String(digits[11..<13])):\(String(digits[13..<15]))"
        }

        func timing(ending end: EventDate?) throws -> SpreadCalendarEvent.Timing {
            if let end {
                guard end.isDay == isDay, end.zone == zone, end.date > date else {
                    throw SpreadCalendarPayloadError.unsupportedTiming
                }
            }
            if isDay { return .allDay(start: display, exclusiveEnd: end?.display) }
            // A floating range has a wall-clock duration. No device timezone is invented.
            return .timed(start: display, end: end?.display, zone: zone,
                          seconds: end.map { Int($0.date.timeIntervalSince(date)) })
        }
    }
}
