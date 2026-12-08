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
#endif
