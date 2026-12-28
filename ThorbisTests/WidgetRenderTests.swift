import SwiftUI
import XCTest
@testable import Thorbis

@MainActor
final class WidgetRenderTests: XCTestCase {
    func testLatestEmptySnapshotWinsOverAQueuedJob() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let state = TodaySnapshot.WriteState()
        let day = Date(timeIntervalSince1970: 1_793_000_000)
        let item = TodaySnapshot.Item(id: "job", at: day, title: "Visit", customer: "", status: "scheduled")
        let original = TodaySnapshot(items: [], writtenAt: day)
        let queued = TodaySnapshot(items: [item], writtenAt: day.addingTimeInterval(1))
        let latest = TodaySnapshot(items: [], writtenAt: day.addingTimeInterval(2))
        TodaySnapshot.saveAsync(original, to: file, using: state, onWrite: {})
        state.queue.sync {}
        XCTAssertEqual(TodaySnapshot.load(from: file), original)
        state.queue.suspend()
        TodaySnapshot.saveAsync(queued, to: file, using: state, onWrite: {})
        TodaySnapshot.saveAsync(latest, to: file, using: state, onWrite: {})
        state.queue.resume()
        state.queue.sync {}
        XCTAssertEqual(TodaySnapshot.load(from: file), latest)
    }

    func testIdenticalItemsSkipWritesAndClearInvalidatesQueuedWork() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let state = TodaySnapshot.WriteState()
        let day = Date(timeIntervalSince1970: 1_793_000_000)
        let item = TodaySnapshot.Item(id: "job", at: day, title: "Visit", customer: "", status: "scheduled")
        let original = TodaySnapshot(items: [item], writtenAt: day)
        let sameJobs = TodaySnapshot(items: [item], writtenAt: day.addingTimeInterval(1))
        TodaySnapshot.saveAsync(original, to: file, using: state, onWrite: {})
        TodaySnapshot.saveAsync(sameJobs, to: file, using: state) { XCTFail("No widget reload for unchanged jobs") }
        state.queue.sync {}
        XCTAssertEqual(TodaySnapshot.load(from: file), original)
        state.queue.suspend()
        TodaySnapshot.saveAsync(sameJobs, to: file, using: state) { XCTFail("A cleared workspace must stay cleared") }
        TodaySnapshot.clear(at: file, using: state)
        state.queue.resume()
        state.queue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testTodaySnapshotPutsTheJobUnderWayFirstAndDropsOtherDays() {
        let calendar = Calendar(identifier: .gregorian)
        let day = Date(timeIntervalSince1970: 1_793_000_000)
        let item = { (id: String, status: String, hours: Double) in
            TodaySnapshot.Item(id: id, at: day.addingTimeInterval(hours * 3600), title: id, customer: "", status: status)
        }
        let snapshot = TodaySnapshot(items: [item("late", "scheduled", 3), item("early", "dispatched", 1),
                                             item("working", "in_progress", -2), item("tomorrow", "scheduled", 30),
                                             item("done", "completed", 0.5)], writtenAt: day)
        XCTAssertEqual(snapshot.upcoming(on: day, calendar: calendar).map(\.id), ["working", "early", "late"])
    }

    /// Outside a widget the family reads as medium, so the today render uses the medium size.
    /// Writes PNGs of the widget surfaces when THORBIS_RENDER_DIR is set (for release notes).
    func testRenderWidgetSurfaces() throws {
        let views: [(String, AnyView, CGSize)] = [
            ("live-activity", AnyView(JobLockScreenView(
                attributes: JobActivityAttributes(jobID: "1", jobNumber: "JOB-002214", title: "AC not cooling",
                                                  customer: "Danielle Marlowe", address: "412 Birchwood Ln"),
                state: .init(status: "en_route", since: .now.addingTimeInterval(-420), waitingToSync: false))
                .background(Color(red: 0.12, green: 0.12, blue: 0.12))), CGSize(width: 360, height: 210)),
            // A step saved without signal: the card says so and offers the following step.
            ("live-activity-waiting", AnyView(JobLockScreenView(
                attributes: JobActivityAttributes(jobID: "1", jobNumber: "JOB-002214", title: "AC not cooling",
                                                  customer: "Danielle Marlowe", address: "412 Birchwood Ln"),
                state: .init(status: "arrived", since: .now.addingTimeInterval(-60), waitingToSync: true))
                .background(Color(red: 0.12, green: 0.12, blue: 0.12))), CGSize(width: 360, height: 210)),
            ("today-medium", AnyView(TodayJobsView(entry: TodayEntry(date: .now, items: TodayJobsWidget.sample, signedOut: false))
                .padding(16).background(WidgetInk.ground)), CGSize(width: 340, height: 170)),
        ]
        for (name, view, size) in views {
            let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage, name)
            if let dir = ProcessInfo.processInfo.environment["THORBIS_RENDER_DIR"] {
                try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
    }
}
