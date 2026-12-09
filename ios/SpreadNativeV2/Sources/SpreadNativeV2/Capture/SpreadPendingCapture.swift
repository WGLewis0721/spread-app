#if canImport(Darwin)
import Darwin
import Foundation

/// An ingress envelope. Its presence means only that a producer captured a request.
struct SpreadPendingCapture: Codable, Equatable {
    struct DayTotal: Codable, Equatable {
        let day: String
        let seconds: Int
    }
    enum Payload: Codable, Equatable {
        case fixedTime(minutes: Int)
        case calendarTask(summary: String, notes: String, estimateMinutes: Int?)
        case trackedTime(days: [DayTotal])
    }

    private(set) var version = 1
    let id: UUID
    let profileID: String
    let destinationID: String
    /// A device-local planner generation. Restoring a plan invalidates old ingress.
    let generation: UUID
    let capturedAt: Date
    var day: String? = nil
    let payload: Payload

    fileprivate var isValid: Bool {
        guard version == 1, !profileID.isEmpty, profileID.utf8.count <= 128,
              !destinationID.isEmpty, destinationID.utf8.count <= 128,
              capturedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
        switch payload {
        case let .fixedTime(minutes):
            return [15, 30, 60].contains(minutes)
        case let .trackedTime(days):
            return !days.isEmpty && days.count <= 8 && days.allSatisfy { (1...90_000).contains($0.seconds) }
        case let .calendarTask(summary, notes, estimateMinutes):
            // These are transport limits. The canonical writer must also apply the planner's field limits.
            return !summary.trimmingCharacters(in: .whitespaces).isEmpty &&
                summary.rangeOfCharacter(from: .newlines) == nil && summary.utf8.count <= 4_096 &&
                !notes.isEmpty && notes.utf8.count <= 18_432 &&
                (estimateMinutes.map { [15, 30, 45, 60, 90, 120, 180, 240, 480].contains($0) } ?? true)
        }
    }

    var wireValue: [String: Any] {
        let date = day ?? SpreadCaptureDestinationSnapshot.dayKey(capturedAt)
        var value: [String: Any]
        switch payload {
        case let .fixedTime(minutes):
            value = ["type": "fixedTime", "minutes": minutes, "day": date]
        case let .calendarTask(summary, notes, estimate):
            value = ["type": "calendarTask", "summary": summary, "notes": notes, "day": date]
            if let estimate { value["estimateMinutes"] = estimate }
        case let .trackedTime(days):
            value = ["type": "trackedTime", "days": days.map { ["day": $0.day, "seconds": $0.seconds] }]
        }
        return ["version": version, "id": id.uuidString, "profileId": profileID, "destinationId": destinationID,
                "generation": generation.uuidString, "capturedAt": ISO8601DateFormatter().string(from: capturedAt),
                "payload": value]
    }
}

/// The caller supplies a private directory inside the App Group.
/// A single non-blocking lock covers the capacity check and publish across processes.
struct SpreadPendingCaptureInbox {
    enum Outcome: Equatable {
        case captured, alreadyCaptured
    }

    enum Failure: Error, Equatable {
        case invalid, identityConflict, full, unavailable
    }

    let directory: URL
    private static let capacity = 32
    private static let envelopeLimit = 65_536

    func capture(_ request: SpreadPendingCapture) throws -> Outcome {
        guard request.isValid else { throw Failure.invalid }
        let payload = try JSONEncoder().encode(request)
        guard payload.count <= Self.envelopeLimit else { throw Failure.invalid }
        return try withLock {
            let files = FileManager.default
            let destination = file(for: request.id)
            if files.fileExists(atPath: destination.path) {
                guard read(destination) == request else { throw Failure.identityConflict }
                return .alreadyCaptured
            }
            let pending = try files.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }
            guard pending.count < Self.capacity else { throw Failure.full }
            #if os(iOS)
            try payload.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try payload.write(to: destination, options: .atomic)
            #endif
            return .captured
        }
    }

    func requests(for profileID: String) throws -> [SpreadPendingCapture] {
        try withLock {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }.compactMap(read)
                .filter { $0.profileID == profileID }
                .sorted { ($0.capturedAt, $0.id.uuidString) < ($1.capturedAt, $1.id.uuidString) }
        }
    }

    func remove(_ request: SpreadPendingCapture) throws {
        try withLock {
            let target = file(for: request.id)
            guard FileManager.default.fileExists(atPath: target.path) else { return }
            guard read(target) == request else { throw Failure.identityConflict }
            try FileManager.default.removeItem(at: target)
        }
    }

    func reassign(_ request: SpreadPendingCapture, to destinationID: String) throws {
        try withLock {
            let target = file(for: request.id)
            guard read(target) == request else { throw Failure.identityConflict }
            let next = SpreadPendingCapture(id: request.id, profileID: request.profileID,
                destinationID: destinationID, generation: request.generation,
                capturedAt: request.capturedAt, day: request.day, payload: request.payload)
            guard next.isValid else { throw Failure.invalid }
            #if os(iOS)
            try JSONEncoder().encode(next).write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try JSONEncoder().encode(next).write(to: target, options: .atomic)
            #endif
        }
    }

    private func file(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private func read(_ url: URL) -> SpreadPendingCapture? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= Self.envelopeLimit,
              let bytes = try? Data(contentsOf: url),
              bytes.count <= Self.envelopeLimit,
              let request = try? JSONDecoder().decode(SpreadPendingCapture.self, from: bytes),
              request.isValid, url.lastPathComponent == file(for: request.id).lastPathComponent else { return nil }
        return request
    }

    func withLock<T>(_ operation: () throws -> T) throws -> T {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockURL = directory.appendingPathComponent(".capture-lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { throw Failure.unavailable }
        defer { _ = close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.unavailable }

        return try operation()
    }
}

struct SpreadCaptureDestinationSnapshot: Codable, Equatable {
    struct Destination: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let actualSeconds: Int
        let budgetSeconds: Int
        let placedSeconds: Int
    }

    let profileId: String
    let generation: UUID
    let destinations: [Destination]
    var week: String? = nil
    var showNamesOnWidgets = false

    static func dayKey(_ date: Date, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }

    static func weekKey(_ date: Date = .now) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar.dateInterval(of: .weekOfYear, for: date).map { dayKey($0.start) }
    }

    static let widgetKind = "SpreadQuickTime"
    private static var key: String {
        "spread.v2.capture.destinations" + (auditToken.map { "." + $0.uuidString } ?? "")
    }
    static func read() -> Self? {
        guard let bytes = shared?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }

    @discardableResult static func publish(_ snapshot: Self?) -> Bool {
        guard read() != snapshot else { return false }
        shared?.set(snapshot.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
        return true
    }

    private static var auditToken: UUID? {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["SPREAD_RITUAL_AUDIT_FIXTURE"] != nil,
              let token = ProcessInfo.processInfo.environment["SPREAD_V2_CAPTURE_AUDIT"] else { return nil }
        return UUID(uuidString: token)
        #else
        return nil
        #endif
    }

    private static var shared: UserDefaults? {
        if auditToken != nil { return .standard }
        return UserDefaults(suiteName: "group.com.graymatter.spread")
    }
    static func inbox() throws -> SpreadPendingCaptureInbox {
        #if os(iOS)
        if let auditToken {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CaptureAudit-\(auditToken)", isDirectory: true)
            return SpreadPendingCaptureInbox(directory: directory)
        }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.graymatter.spread") else {
            throw SpreadPendingCaptureInbox.Failure.unavailable
        }
        return SpreadPendingCaptureInbox(directory: container.appendingPathComponent("pending-capture-v1", isDirectory: true))
        #else
        throw SpreadPendingCaptureInbox.Failure.unavailable
        #endif
    }
}
#endif
