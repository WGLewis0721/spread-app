import Foundation

enum SpreadTimekeepingMath {
    struct Balance: Equatable {
        let secondsLeftToPlace: TimeInterval
        /// Negative values are an overrun; the UI can show how far over budget the user went.
        let secondsLeftToSpend: TimeInterval
    }

    static func balance(budgetSeconds: TimeInterval, placedSeconds: TimeInterval,
                        actualSeconds: TimeInterval) -> Balance {
        Balance(secondsLeftToPlace: budgetSeconds - placedSeconds,
                secondsLeftToSpend: budgetSeconds - actualSeconds)
    }

    enum Failure: Error {
        case invalidSegment, unavailableCalendarDay
    }

    /// The caller supplies closed active intervals whose clock continuity has been verified. Breaks and pauses are
    /// absent. Day keys are start instants in the supplied calendar and time zone, independent of the viewing zone.
    static func actualByDay(active: [DateInterval], calendar: Calendar) throws -> [Date: TimeInterval] {
        var result: [Date: TimeInterval] = [:]
        var previousEnd: Date?
        for segment in active {
            guard segment.duration.isFinite, segment.duration > 0,
                  previousEnd.map({ $0 <= segment.start }) ?? true else { throw Failure.invalidSegment }
            var start = segment.start
            while start < segment.end {
                guard let day = calendar.dateInterval(of: .day, for: start), day.end > start else {
                    throw Failure.unavailableCalendarDay
                }
                let end = min(day.end, segment.end)
                result[day.start, default: 0] += end.timeIntervalSince(start)
                start = end
            }
            previousEnd = segment.end
        }
        return result
    }
}
