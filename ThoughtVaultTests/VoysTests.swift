#if os(macOS)
import XCTest
@testable import ThoughtVault

@MainActor
final class VoysTests: XCTestCase {
    func testNativeMessagesRequireOptIn() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = VoysHost.url("edge")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        let status = "active:" + UUID().uuidString
        let body = try JSONEncoder().encode("edge:" + status)
        let frame = Data([UInt8(body.count), 0, 0, 0]) + body
        for enabled in [false, true] {
            defaults.set(enabled, forKey: "voysEnabled")
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: frame)
            try pipe.fileHandleForWriting.close()
            try VoysHost.run(input: pipe.fileHandleForReading, defaults: defaults)
            XCTAssertEqual(VoysHost.current("edge"), enabled ? status : nil)
        }
    }

    func testStatusAndExpiration() throws {
        let file = VoysHost.url("chrome")
        try FileManager.default.createDirectory(at: VoysHost.directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let status = "active:" + UUID().uuidString
        try Data(status.utf8).write(to: file)
        XCTAssertEqual(VoysHost.current("chrome"), status)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5)], ofItemAtPath: file.path)
        XCTAssertNil(VoysHost.current("chrome"))
        XCTAssertTrue(VoysHost.valid("hold:" + UUID().uuidString))
        XCTAssertTrue(VoysHost.valid("idle"))
        for invalid in ["hold:", "active:06123456", "idle:extra", "record", status + ":extra"] {
            XCTAssertFalse(VoysHost.valid(invalid))
        }
        XCTAssertFalse(VoysHost.allowed("chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"))
    }
}
#endif
