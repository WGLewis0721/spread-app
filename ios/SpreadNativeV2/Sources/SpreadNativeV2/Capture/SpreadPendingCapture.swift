#if canImport(Darwin)
import Darwin
import Foundation

/// An ingress envelope. Its presence means only that a producer captured a request.
struct SpreadPendingCapture: Codable, Equatable {
    enum Payload: Codable, Equatable {
        case fixedTime(minutes: Int)
        case calendarTask(summary: String, notes: String, estimateMinutes: Int?)
    }

    private(set) var version = 1
    let id: UUID
    let profileID: String
    let destinationID: String
    /// A device-local generation issued by the future canonical writer. Restoring a plan invalidates old ingress.
    let generation: UUID
    let capturedAt: Date
    let payload: Payload

    fileprivate var isValid: Bool {
        guard version == 1, !profileID.isEmpty, profileID.utf8.count <= 128,
              !destinationID.isEmpty, destinationID.utf8.count <= 128,
              capturedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
        switch payload {
        case let .fixedTime(minutes):
            return [15, 30, 60].contains(minutes)
        case let .calendarTask(summary, notes, estimateMinutes):
            // These are transport limits. The canonical writer must also apply the planner's field limits.
            return !summary.trimmingCharacters(in: .whitespaces).isEmpty &&
                summary.rangeOfCharacter(from: .newlines) == nil && summary.utf8.count <= 4_096 &&
                !notes.isEmpty && notes.utf8.count <= 18_432 &&
                (estimateMinutes.map { [15, 30, 45, 60, 90, 120, 180, 240, 480].contains($0) } ?? true)
        }
    }
}

/// The caller supplies a private directory inside the App Group. No production surface writes here yet.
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
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockURL = directory.appendingPathComponent(".capture-lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { throw Failure.unavailable }
        defer { _ = close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.unavailable }

        let destination = directory.appendingPathComponent(request.id.uuidString).appendingPathExtension("json")
        if files.fileExists(atPath: destination.path) {
            let attributes = try files.attributesOfItem(atPath: destination.path)
            guard let size = attributes[.size] as? NSNumber, size.intValue <= Self.envelopeLimit,
                  let existing = try? JSONDecoder().decode(SpreadPendingCapture.self, from: Data(contentsOf: destination)),
                  existing == request else { throw Failure.identityConflict }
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
#endif
