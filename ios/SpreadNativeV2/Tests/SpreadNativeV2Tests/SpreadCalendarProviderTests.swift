#if canImport(UniformTypeIdentifiers)
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import SpreadNativeV2

final class SpreadCalendarProviderTests: XCTestCase {
    func testFileProviderReadsAndCleansOwnedCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let owned = directory.appendingPathComponent("owned")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let producerFile = directory.appendingPathComponent("meeting.ics")
        let payload = """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VEVENT
            UID:synthetic
            DTSTART:20261208T160000Z
            SUMMARY:Planning review
            END:VEVENT
            END:VCALENDAR
            """
        try Data(payload.utf8).write(to: producerFile)
        let type = try XCTUnwrap(UTType(filenameExtension: "ics"))
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { finish in
            finish(producerFile, false, nil)
            return nil
        }
        let result = try await SpreadCalendarProvider.inspect(provider, in: owned)
        XCTAssertEqual(result.registeredTypes, [type.identifier])
        XCTAssertEqual(result.usedType, type.identifier)
        XCTAssertEqual(result.byteCount, payload.utf8.count)
        XCTAssertEqual(result.events.map(\.summary), ["Planning review"])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: owned.path).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: producerFile.path))
    }

    func testURLRepresentationIsIgnored() async {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.url.identifier, visibility: .all) { _ in
            XCTFail("A URL representation must not be read")
            return nil
        }
        do {
            _ = try await SpreadCalendarProvider.inspect(provider, in: FileManager.default.temporaryDirectory)
            XCTFail("An arbitrary URL cannot supply a calendar event")
        } catch SpreadCalendarProvider.Failure.unsupportedProvider {
            // Expected.
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    func testStructuredTextAndOrdinaryTextUseTheSamePayloadValidation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let textType = UTType.utf8PlainText.identifier
        let body = """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VEVENT
            UID:synthetic-text
            DTSTART:20261208T160000Z
            SUMMARY:Text invitation
            END:VEVENT
            END:VCALENDAR
            """
        func provider(_ text: String) -> NSItemProvider {
            let item = NSItemProvider()
            item.registerDataRepresentation(forTypeIdentifier: textType, visibility: .all) { finish in
                finish(Data(text.utf8), nil)
                return nil
            }
            return item
        }
        let result = try await SpreadCalendarProvider.inspect(provider(body), in: directory)
        XCTAssertEqual(result.registeredTypes, [textType])
        XCTAssertEqual(result.usedType, textType)
        XCTAssertEqual(result.events.first?.summary, "Text invitation")
        do {
            _ = try await SpreadCalendarProvider.inspect(provider("Ordinary shared text"), in: directory)
            XCTFail("Only structured calendar text can become an event preview")
        } catch SpreadCalendarPayloadError.unsupported {
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }
}
#endif
