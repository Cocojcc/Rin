import XCTest
@testable import Rin

/// History on disk: each finished bucket is appended to a journal instead of rewriting the whole
/// file, and the next launch folds the journal back in.
final class HistoryJournalTests: XCTestCase {
    private var folder: URL!
    private var plist: URL { folder.appendingPathComponent("history.plist") }
    private var journal: URL { folder.appendingPathComponent("history.journal") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rin-history-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Readings every 10 s for `minutes`, starting on a five-minute mark an hour ago, or `after` minutes past it.
    private func feed(_ history: History, minutes: Int, after: Int = 0, cpu: Double = 0.5) {
        let now = Date().timeIntervalSince1970
        let start = (now / 300).rounded(.down) * 300 - 3600 + Double(after * 60)
        for i in 0...(minutes * 6) {
            var s = Snapshot()
            s.date = Date(timeIntervalSince1970: start + Double(i) * 10)
            s.cpu.total = cpu
            history.record(s)
        }
    }

    private func size(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    func testFinishedBucketsAreAppendedNotRewritten() {
        let history = History(folder: folder)
        feed(history, minutes: 10)
        XCTAssertEqual(history.minutes.count, 10)
        XCTAssertEqual(history.fives.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path))
        // A few hundred bytes a bucket, not the whole history each time.
        XCTAssertGreaterThan(size(journal), 0)
        XCTAssertLessThan(size(journal), 12 * 1024)
    }

    func testTheNextLaunchReadsTheJournalAndFoldsItIn() throws {
        let first = History(folder: folder)
        feed(first, minutes: 10, cpu: 0.42)

        let second = History(folder: folder)
        XCTAssertEqual(second.minutes.map(\.start), first.minutes.map(\.start))
        XCTAssertEqual(second.fives.map(\.start), first.fives.map(\.start))
        XCTAssertEqual(second.minutes.last!.avg[Metric.cpu.rawValue], 42, accuracy: 0.001)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testARecordCutShortIsDropped() throws {
        let first = History(folder: folder)
        feed(first, minutes: 6)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.seekToEnd()
        // A minute record whose length says 255 bytes, cut off after three.
        try handle.write(contentsOf: Data([0, 255, 0, 0, 0, 1, 2, 3]))
        try handle.close()

        let second = History(folder: folder)
        XCTAssertEqual(second.minutes.map(\.start), first.minutes.map(\.start))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    /// A save that wrote the plist but stopped before emptying the journal.
    func testBucketsAlreadySavedAreNotCountedTwice() throws {
        let first = History(folder: folder)
        feed(first, minutes: 6)
        let journaled = try Data(contentsOf: journal)
        first.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        try journaled.write(to: journal)

        let second = History(folder: folder)
        XCTAssertEqual(second.minutes.map(\.start), first.minutes.map(\.start))
        XCTAssertEqual(second.fives.map(\.start), first.fives.map(\.start))
    }

    func testSaveWritesEverythingAndEmptiesTheJournal() throws {
        let history = History(folder: folder)
        feed(history, minutes: 4)
        history.save()
        XCTAssertGreaterThan(size(plist), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        feed(history, minutes: 8, after: 4)
        XCTAssertEqual(history.minutes.count, 12)
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertEqual(History(folder: folder).minutes.map(\.start), history.minutes.map(\.start))
    }
}
