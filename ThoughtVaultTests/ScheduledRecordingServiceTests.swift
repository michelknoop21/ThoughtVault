import XCTest
@testable import ThoughtVault

@MainActor
final class ScheduledRecordingServiceTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private var started: [String] = []
    private var busy = false

    private func makeService() -> ScheduledRecordingService {
        // The timer never ends on its own; tests call fire() to simulate the start time.
        let service = ScheduledRecordingService(
            now: { [unowned self] in clock },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        service.configure(isBusy: { [unowned self] in busy }, start: { [unowned self] in started.append($0.id) })
        return service
    }

    private func meeting(startingIn seconds: TimeInterval) -> CalendarEvent {
        CalendarEvent(
            id: "m1", title: "Weekoverleg",
            date: clock.addingTimeInterval(seconds), endDate: clock.addingTimeInterval(seconds + 1800),
            meetingURL: nil, platform: .teams, calendarTitle: "Werk"
        )
    }

    func testStartsAtMeetingStart() async {
        let service = makeService()
        service.schedule(meeting(startingIn: 180))
        XCTAssertEqual(service.phase, .scheduled)
        clock = clock.addingTimeInterval(180)
        await service.fire()
        XCTAssertEqual(started, ["m1"])
        XCTAssertNil(service.phase)
        XCTAssertNil(service.meeting)
    }

    func testMissedStartIsDropped() async {
        let service = makeService()
        service.schedule(meeting(startingIn: 180))
        clock = clock.addingTimeInterval(180 + ScheduledRecordingService.lateTolerance + 1)
        await service.fire()
        XCTAssertTrue(started.isEmpty)
        XCTAssertNil(service.phase)
    }

    func testRunningRecordingBlocksStart() async {
        let service = makeService()
        service.schedule(meeting(startingIn: 60))
        busy = true
        clock = clock.addingTimeInterval(60)
        await service.fire()
        XCTAssertTrue(started.isEmpty)
        XCTAssertEqual(service.phase, .blocked)
        XCTAssertEqual(service.meeting?.id, "m1")
    }

    func testCancelPreventsStart() async {
        let service = makeService()
        service.schedule(meeting(startingIn: 60))
        service.cancel()
        clock = clock.addingTimeInterval(60)
        await service.fire()
        XCTAssertTrue(started.isEmpty)
        XCTAssertNil(service.meeting)
    }

    func testStartNowSkipsTheWait() async {
        let service = makeService()
        service.schedule(meeting(startingIn: 240))
        await service.startNow()
        XCTAssertEqual(started, ["m1"])
        XCTAssertNil(service.phase)
        await service.fire()
        XCTAssertEqual(started, ["m1"])
    }

    func testTimerFiresWithRealSleep() async throws {
        let service = ScheduledRecordingService(now: { [unowned self] in clock }, sleep: { _ in })
        service.configure(isBusy: { false }, start: { [unowned self] in started.append($0.id) })
        service.schedule(meeting(startingIn: 0))
        for _ in 0..<50 where started.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(started, ["m1"])
    }
}
