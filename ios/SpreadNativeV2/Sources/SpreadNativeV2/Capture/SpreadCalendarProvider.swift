#if canImport(UniformTypeIdentifiers)
import Foundation
import UniformTypeIdentifiers

/// Reads one provider representation at a time. The host's temporary file is only valid inside its callback.
enum SpreadCalendarProvider {
    struct Inspection {
        let registeredTypes: [String]
        let usedType: String
        let byteCount: Int
        let events: [SpreadCalendarEvent]
    }

    enum Failure: Error {
        case unsupportedProvider, unreadableFile
    }

    static func inspect(_ provider: NSItemProvider, in directory: URL) async throws -> Inspection {
        let registeredTypes = provider.registeredTypeIdentifiers
        // Prefer the actual .ics representation and the calendar event UTI. Plain text still has to parse as VCALENDAR.
        let matchingFile = UTType(filenameExtension: "ics")?.identifier
        let supported = [matchingFile, UTType.calendarEvent.identifier, UTType.utf8PlainText.identifier,
                         UTType.plainText.identifier].compactMap { $0 }
        guard let type = supported.first(where: provider.hasItemConformingToTypeIdentifier) else {
            throw Failure.unsupportedProvider
        }
        let ownedURL: URL = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    if let error { throw error }
                    guard let url else { throw Failure.unreadableFile }
                    let copied = try copyBoundedFile(from: url, into: directory)
                    continuation.resume(returning: copied)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        defer { try? FileManager.default.removeItem(at: ownedURL) }
        let data = try Data(contentsOf: ownedURL)
        return Inspection(registeredTypes: registeredTypes, usedType: type, byteCount: data.count,
                          events: try SpreadCalendarPayload.parse(data))
    }

    private static func copyBoundedFile(from url: URL, into directory: URL) throws -> URL {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw Failure.unreadableFile
        }
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var data = Data()
        // A size check on the URL alone would not enforce the bound if the file changes during the read.
        while let part = try source.read(upToCount: min(16_384, SpreadCalendarPayload.byteLimit + 1 - data.count)),
              !part.isEmpty {
            data.append(part)
            guard data.count <= SpreadCalendarPayload.byteLimit else { throw SpreadCalendarPayloadError.tooLarge }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ownedURL = directory.appendingPathComponent(UUID().uuidString, isDirectory: false)
        try data.write(to: ownedURL, options: .atomic)
        return ownedURL
    }
}

#if DEBUG && os(iOS)
import os

/// Exercises an installed app's Foundation provider inside the simulator with synthetic data.
public enum SpreadCalendarProbeLauncher {
    @MainActor private static var started = false

    @MainActor
    public static func startIfRequested() {
        guard !started, ProcessInfo.processInfo.arguments.contains("-SpreadV2CheckCalendarProvider") else { return }
        started = true
        Task { await checkSyntheticFile() }
    }

    @MainActor
    private static func checkSyntheticFile() async {
        let log = Logger(subsystem: "com.graymatter.spread.V2CaptureProbe", category: "calendar")
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let url = workspace.appendingPathComponent("synthetic-review.ics")
            let calendar = """
                BEGIN:VCALENDAR
                VERSION:2.0
                BEGIN:VEVENT
                UID:spread-v2-installed-probe@example.test
                SUMMARY:Design review
                DTSTART:20261208T130000Z
                DTEND:20261208T135000Z
                END:VEVENT
                END:VCALENDAR
                """
            try Data(calendar.utf8).write(to: url)
            let type = UTType(filenameExtension: "ics") ?? .calendarEvent
            let provider = NSItemProvider()
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { complete in
                complete(url, false, nil)
                return nil
            }
            let result = try await SpreadCalendarProvider.inspect(provider, in: workspace.appendingPathComponent("owned"))
            guard result.events.count == 1, let event = result.events.first,
                  event.summary == "Design review",
                  case let .timed(_, _, zone, seconds) = event.timing,
                  zone == "UTC", seconds == 3_000 else {
                log.error("Synthetic calendar preview fields did not match")
                return
            }
            let types = result.registeredTypes.joined(separator: ", ")
            log.notice("Synthetic calendar file parsed; registered \(types, privacy: .public); used \(result.usedType, privacy: .public); \(result.byteCount, privacy: .public) bytes; 50 minutes, UTC")
        } catch {
            log.error("Synthetic calendar provider could not be inspected")
        }
    }
}
#endif
#endif
