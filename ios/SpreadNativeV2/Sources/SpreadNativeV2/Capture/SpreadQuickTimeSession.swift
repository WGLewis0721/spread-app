#if canImport(Darwin)
import Foundation
import CryptoKit
import Darwin

struct SpreadQuickTimeSession: Codable, Equatable {
    struct Clock: Codable, Equatable {
        let wall: Date
        let uptime: TimeInterval

        static func read() -> Self {
            Self(wall: .now, uptime: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000)
        }
    }
    enum Phase: String, Codable { case running, paused, review, pending }
    enum Failure: LocalizedError {
        case differentSession, unverifiedTime, empty, staleDestination
        var errorDescription: String? {
            switch self {
            case .differentSession: return "Tracking changed. Open Spread to see the current session."
            case .unverifiedTime: return "The clock changed. Review your tracked time in Spread."
            case .empty: return "Track at least one second before saving."
            case .staleDestination: return "Open Spread and select the Life area again."
            }
        }
    }

    let id: UUID
    let profile: String
    let generation: UUID
    let area: String
    let timeZone: String
    var revision = 0
    var phase: Phase = .running
    var started: Clock?
    var intervals: [DateInterval] = []
    var pending: SpreadPendingCapture?

    var closedSeconds: TimeInterval { intervals.reduce(0) { $0 + $1.duration } }
    var elapsedOrigin: Date? { started?.wall.addingTimeInterval(-closedSeconds) }

    mutating func pause(at clock: Clock) {
        guard phase == .running, let start = started else { return }
        let wall = clock.wall.timeIntervalSince(start.wall)
        let monotonic = clock.uptime - start.uptime
        if wall >= 0, monotonic >= 0, wall <= 7 * 86_400, abs(wall - monotonic) < 5,
           intervals.last.map({ $0.end <= start.wall }) ?? true, intervals.count < 256 {
            if monotonic >= 1 { intervals.append(DateInterval(start: start.wall, duration: min(wall, monotonic))) }
            phase = .paused
        } else {
            phase = .review
        }
        started = nil
        revision += 1
    }

    mutating func resume(at clock: Clock) {
        guard phase == .paused else { return }
        started = clock
        phase = .running
        revision += 1
    }

    mutating func prepareSave(at clock: Clock, acceptingClosedTime: Bool) throws {
        if phase == .pending { return }
        if phase == .running { pause(at: clock) }
        if phase == .review, !acceptingClosedTime { throw Failure.unverifiedTime }
        guard let zone = TimeZone(identifier: timeZone) else { throw Failure.unverifiedTime }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let totals = try SpreadTimekeepingMath.actualByDay(active: intervals, calendar: calendar)
        let days = totals.sorted { $0.key < $1.key }.compactMap { date, duration -> SpreadPendingCapture.DayTotal? in
            let seconds = Int(duration.rounded(.down))
            return seconds > 0 ? .init(day: SpreadCaptureDestinationSnapshot.dayKey(date, timeZone: zone), seconds: seconds) : nil
        }
        guard !days.isEmpty else { throw Failure.empty }
        guard days.count <= 8, days.reduce(0, { $0 + $1.seconds }) <= 7 * 86_400 else { throw Failure.unverifiedTime }
        pending = SpreadPendingCapture(id: id, profileID: profile, destinationID: area, generation: generation,
            capturedAt: clock.wall, payload: .trackedTime(days: days))
        phase = .pending
        revision += 1
    }
}

struct SpreadQuickTimeSessionStore {
    enum Change: String { case pause, resume, save, saveClosed, discard }
    let inbox: SpreadPendingCaptureInbox

    func read(_ profile: String) throws -> SpreadQuickTimeSession? {
        try inbox.withLock { try load(profile) }
    }

    func start(_ destination: SpreadCaptureDestinationSnapshot.Destination, in context: SpreadCaptureDestinationSnapshot) throws -> SpreadQuickTimeSession {
        try inbox.withLock {
            guard try load(context.profileId) == nil else { throw SpreadQuickTimeSession.Failure.differentSession }
            let session = SpreadQuickTimeSession(id: UUID(), profile: context.profileId, generation: context.generation,
                area: destination.id, timeZone: TimeZone.current.identifier, started: .read())
            try write(session)
            return session
        }
    }

    @discardableResult func change(_ action: Change, matching expected: SpreadQuickTimeSession) throws -> SpreadQuickTimeSession? {
        let saved = try inbox.withLock { () -> SpreadQuickTimeSession? in
            guard var session = try load(expected.profile), session.id == expected.id,
                  session.revision == expected.revision else { throw SpreadQuickTimeSession.Failure.differentSession }
            if action == .discard {
                guard session.phase != .pending else { throw SpreadQuickTimeSession.Failure.differentSession }
                try FileManager.default.removeItem(at: file(session.profile))
                return nil
            }
            let clock = SpreadQuickTimeSession.Clock.read()
            do {
                switch action {
                case .pause: session.pause(at: clock)
                case .resume: session.resume(at: clock)
                case .save, .saveClosed: try session.prepareSave(at: clock, acceptingClosedTime: action == .saveClosed)
                case .discard: break
                }
            } catch {
                try write(session)
                throw error
            }
            try write(session)
            return session
        }
        if let pending = saved?.pending { _ = try inbox.capture(pending) }
        return saved
    }

    func acknowledge(_ pending: SpreadPendingCapture) throws {
        try inbox.withLock {
            guard let session = try load(pending.profileID), session.phase == .pending,
                  session.id == pending.id, session.generation == pending.generation else { return }
            try FileManager.default.removeItem(at: file(session.profile))
        }
    }

    private func file(_ profile: String) -> URL {
        let digest = SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined()
        return inbox.directory.appendingPathComponent("time-session-\(digest).data")
    }

    private func load(_ profile: String) throws -> SpreadQuickTimeSession? {
        let path = file(profile)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try JSONDecoder().decode(SpreadQuickTimeSession.self, from: Data(contentsOf: path))
    }

    private func write(_ session: SpreadQuickTimeSession) throws {
        #if os(iOS)
        try JSONEncoder().encode(session).write(to: file(session.profile), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try JSONEncoder().encode(session).write(to: file(session.profile), options: .atomic)
        #endif
    }
}
#endif
