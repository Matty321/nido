// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

private func entry(domain: String, at time: Date) -> EgressLogEntry {
    EgressLogEntry(time: time, domain: domain, ip: "151.101.2.132", port: 443, proto: .tcp, verdict: .name)
}

@Suite struct EgressLogCursorTests {
    @Test func cursorReadsOnlyNewLines() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let lines = [entry(domain: "a.org", at: t0), entry(domain: "b.org", at: t0.addingTimeInterval(1)),
                     entry(domain: "c.org", at: t0.addingTimeInterval(1))]
        // Never watched: only lines from the second of `since` on.
        var (fresh, cursor) = EgressLogCursor.newEntries(lines, after: nil, since: t0.addingTimeInterval(1))
        #expect(fresh.map(\.domain) == ["b.org", "c.org"])
        #expect(cursor == EgressLogCursor(time: t0.addingTimeInterval(1), seen: 2))
        // Same file: nothing new; one more line in the same second: just that one.
        (fresh, cursor) = EgressLogCursor.newEntries(lines, after: cursor, since: t0)
        #expect(fresh.isEmpty)
        let more = lines + [entry(domain: "d.org", at: t0.addingTimeInterval(1))]
        (fresh, cursor) = EgressLogCursor.newEntries(more, after: cursor, since: t0)
        #expect(fresh.map(\.domain) == ["d.org"])
        // A log that went back in time starts over from its end.
        (fresh, cursor) = EgressLogCursor.newEntries(
            [entry(domain: "e.org", at: t0.addingTimeInterval(-50))], after: cursor, since: t0)
        #expect(fresh.isEmpty)
        #expect(cursor?.time == t0.addingTimeInterval(-50))
    }

    /// No cursor: the second of `since` counts whole, so a block logged in that same second is
    /// not skipped.
    @Test func sameSecondBlockIsNotSkipped() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let lines = [entry(domain: "a.org", at: t0.addingTimeInterval(-1)), entry(domain: "b.org", at: t0)]
        let (fresh, _) = EgressLogCursor.newEntries(lines, after: nil, since: t0.addingTimeInterval(0.7))
        #expect(fresh.map(\.domain) == ["b.org"])
    }

    /// #15: the log rotates while a read is between its two files (`egress.log.1`, `egress.log`).
    /// The reader must never see an older log than the last read: the cursor would go back and
    /// the next read would report the blocks of the rotated file again.
    @Test func rotationDuringAReadRepeatsNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nido-rot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("egress.log")
        let rotated = dir.appendingPathComponent("egress.log.1")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func write(_ domains: [String], at seconds: [Double], to url: URL) throws {
            var data = Data()
            for (domain, second) in zip(domains, seconds) {
                data += try encoder.encode(entry(domain: domain, at: t0.addingTimeInterval(second))) + Data([0x0A])
            }
            try data.write(to: url)
            chmod(url.path, 0o600)
        }
        try write(["old1.org", "old2.org"], at: [0, 1], to: rotated)
        try write(["a.org", "b.org"], at: [2, 3], to: log)

        var reported: [String?] = []
        var (fresh, cursor) = EgressLogCursor.newEntries(EgressLog.readEntries(at: log), after: nil, since: t0)
        reported += fresh.map(\.domain)
        // The writer rotates in the middle of the next read, before writing the new file.
        let entries = EgressLog.readEntries(at: log, betweenOpens: {
            try? FileManager.default.removeItem(at: rotated)
            try? FileManager.default.moveItem(at: log, to: rotated)
        })
        (fresh, cursor) = EgressLogCursor.newEntries(entries, after: cursor, since: t0)
        reported += fresh.map(\.domain)
        try write(["c.org"], at: [4], to: log)
        (fresh, cursor) = EgressLogCursor.newEntries(EgressLog.readEntries(at: log), after: cursor, since: t0)
        reported += fresh.map(\.domain)

        #expect(reported == ["old1.org", "old2.org", "a.org", "b.org", "c.org"])
    }
}
