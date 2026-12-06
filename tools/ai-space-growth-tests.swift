import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    if !condition() { throw TestFailure(message: "\(message) (line \(line))") }
}

private let megabyte: Int64 = 1_000_000
private let gigabyte: Int64 = 1_000_000_000

@main
struct AISpaceGrowthTests {
    static func main() {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try testGrowthRoundTrip(in: root)
            try testGrowthBaseline(in: root)
            try testGrowthStatus()
            try testGrowthLimitAndBadFile(in: root)
            print("ai-space growth tests passed")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    // MARK: Growth

    private static func testGrowthRoundTrip(in root: URL) throws {
        // The folder does not exist yet: saving creates it.
        let file = root.appendingPathComponent("support/Clero/growth.json")
        let cleaned = Date(timeIntervalSince1970: 1_800_000_000)
        var growth = AISpaceGrowth(storageURL: file)
        try expect(growth.records.isEmpty, "a missing file starts empty")
        try expect(growth.status(for: "claude", size: 9 * gigabyte, measured: true) == nil, "never cleaned shows nothing")

        growth.recordCleanUp(["claude": (freed: 4 * gigabyte, sizeBefore: 5 * gigabyte)], at: cleaned)
        try expect(growth.lastSaveError == nil, "save failed: \(growth.lastSaveError ?? "")")
        try expect(growth.awaitsMeasurement("claude") && !growth.awaitsMeasurement("codex"), "pending after clean-up")

        var reloaded = AISpaceGrowth(storageURL: file)
        try expect(reloaded.records == growth.records, "records differ after reload")
        try expect(reloaded.records["claude"] == AISpaceGrowthRecord(cleanedAt: cleaned, baseline: 1 * gigabyte,
                                                                     freed: 4 * gigabyte, settled: false), "saved record")
        // The pending state survives a restart, and so does the settled baseline.
        try expect(reloaded.recordMeasurement(of: "claude", size: 1_200 * megabyte, at: cleaned.addingTimeInterval(30)), "settle")
        try expect(AISpaceGrowth(storageURL: file).records["claude"]?.baseline == 1_200 * megabyte, "baseline not saved")
        try expect(AISpaceGrowth(storageURL: file).records["claude"]?.settled == true, "settled not saved")
    }

    private static func testGrowthBaseline(in root: URL) throws {
        let cleaned = Date(timeIntervalSince1970: 1_800_000_000)
        var growth = AISpaceGrowth(storageURL: nil)
        try expect(!growth.recordMeasurement(of: "npm", size: 5 * gigabyte), "a source never cleaned got a record")
        try expect(growth.records.isEmpty, "records without a clean-up")

        growth.recordCleanUp(["npm": (freed: 3 * gigabyte, sizeBefore: 5 * gigabyte)], at: cleaned)
        // Until the scan after the clean-up measures the source, the page shows the time but no growth, even
        // though the number it still shows from the previous scan is far above the estimate.
        var status = growth.status(for: "npm", size: 5 * gigabyte, measured: false)
        try expect(status?.cleanedAt == cleaned && status?.regrown == nil, "growth shown from a stale size")
        try expect(growth.status(for: "npm", size: 5 * gigabyte, measured: true)?.regrown == nil, "growth before the baseline settled")

        // A second batch before that scan adds to what the clean-up freed.
        growth.recordCleanUp(["npm": (freed: 1 * gigabyte, sizeBefore: 2 * gigabyte)], at: cleaned.addingTimeInterval(5))
        try expect(growth.records["npm"]?.freed == 4 * gigabyte, "freed \(growth.records["npm"]?.freed ?? -1)")

        try expect(growth.recordMeasurement(of: "npm", size: 900 * megabyte, at: cleaned.addingTimeInterval(20)), "settle")
        try expect(growth.records["npm"]?.baseline == 900 * megabyte && !growth.awaitsMeasurement("npm"), "baseline")
        // Later measurements leave the baseline alone.
        try expect(!growth.recordMeasurement(of: "npm", size: 3 * gigabyte, at: cleaned.addingTimeInterval(60)), "moved")
        try expect(growth.records["npm"]?.baseline == 900 * megabyte, "baseline moved")
        status = growth.status(for: "npm", size: 3 * gigabyte, measured: true)
        try expect(status?.regrown == 2_100 * megabyte && status?.freed == 4 * gigabyte, "regrown \(String(describing: status))")

        // The next clean-up starts over.
        growth.recordCleanUp(["npm": (freed: 2 * gigabyte, sizeBefore: 3 * gigabyte)], at: cleaned.addingTimeInterval(86_400))
        try expect(growth.records["npm"]?.freed == 2 * gigabyte && growth.awaitsMeasurement("npm"), "second clean-up")

        // A source that is gone after the clean-up has a baseline of zero.
        growth.recordCleanUp(["gone": (freed: 1 * gigabyte, sizeBefore: 1 * gigabyte)], at: cleaned)
        growth.recordMeasurement(of: "gone", size: 0, at: cleaned.addingTimeInterval(10))
        try expect(growth.records["gone"]?.baseline == 0, "baseline of a removed source")
        try expect(growth.status(for: "gone", size: 700 * megabyte, measured: true)?.regrown == 700 * megabyte, "regrown from nothing")

        // The app quit before the scan finished: days later the estimate from the clean-up stays the baseline.
        growth.recordCleanUp(["late": (freed: 6 * gigabyte, sizeBefore: 8 * gigabyte)], at: cleaned)
        growth.recordMeasurement(of: "late", size: 5 * gigabyte, at: cleaned.addingTimeInterval(3 * 86_400))
        try expect(growth.records["late"]?.baseline == 2 * gigabyte && growth.records["late"]?.settled == true, "late baseline")
        try expect(growth.status(for: "late", size: 5 * gigabyte, measured: true)?.regrown == 3 * gigabyte, "late regrown")
    }

    private static func testGrowthStatus() throws {
        let cleaned = Date(timeIntervalSince1970: 1_800_000_000)
        var growth = AISpaceGrowth(storageURL: nil)
        growth.recordCleanUp(["xcode": (freed: 10 * gigabyte, sizeBefore: 12 * gigabyte)], at: cleaned)
        growth.recordMeasurement(of: "xcode", size: 2 * gigabyte, at: cleaned.addingTimeInterval(10))

        func regrown(_ size: Int64, measured: Bool = true) -> Int64? {
            growth.status(for: "xcode", size: size, measured: measured)?.regrown
        }
        try expect(regrown(2 * gigabyte) == nil, "no growth")
        try expect(regrown(2 * gigabyte + 49 * megabyte) == nil, "growth below the threshold is noise")
        try expect(regrown(2 * gigabyte + 50 * megabyte) == 50 * megabyte, "growth at the threshold")
        try expect(regrown(5_200 * megabyte) == 3_200 * megabyte, "3.2 GB grown back")
        try expect(regrown(1 * gigabyte) == nil, "a source that shrank further")
        try expect(regrown(9 * gigabyte, measured: false) == nil, "a size being updated")
        // Without noticeable growth the time of the clean-up is still there.
        try expect(growth.status(for: "xcode", size: 2 * gigabyte, measured: true)?.cleanedAt == cleaned, "time of the clean-up")
        try expect(growth.status(for: "other", size: 9 * gigabyte, measured: true) == nil, "another source")
    }

    private static func testGrowthLimitAndBadFile(in root: URL) throws {
        let file = root.appendingPathComponent("limit.json")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var growth = AISpaceGrowth(storageURL: file)
        for index in 0..<(AISpaceGrowth.limit + 25) {
            growth.recordCleanUp(["source-\(index)": (freed: megabyte, sizeBefore: 2 * megabyte)],
                                 at: start.addingTimeInterval(TimeInterval(index)))
        }
        try expect(growth.records.count == AISpaceGrowth.limit, "kept \(growth.records.count) records")
        try expect(growth.records["source-0"] == nil && growth.records["source-24"] == nil, "oldest records kept")
        try expect(growth.records["source-25"] != nil && growth.records["source-\(AISpaceGrowth.limit + 24)"] != nil, "newest dropped")
        try expect(AISpaceGrowth(storageURL: file).records.count == AISpaceGrowth.limit, "file holds more than the limit")

        let broken = root.appendingPathComponent("broken.json")
        try Data("not json".utf8).write(to: broken)
        var recovered = AISpaceGrowth(storageURL: broken)
        try expect(recovered.records.isEmpty, "an unreadable file did not start empty")
        recovered.recordCleanUp(["npm": (freed: megabyte, sizeBefore: megabyte)], at: start)
        try expect(AISpaceGrowth(storageURL: broken).records.count == 1, "an unreadable file was not replaced")
    }
}
