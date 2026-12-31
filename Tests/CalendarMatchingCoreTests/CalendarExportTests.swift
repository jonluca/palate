import Foundation
import Testing

@testable import CalendarMatchingCore

@Suite("Single-event calendar exports")
struct CalendarExportTests {
  @Test("Preserve visit details, fractional times and the recovery marker")
  func fields() throws {
    let draft = CalendarExport(visitID: "雪's-table", title: "Dîner 🍜", startMs: 1_000.5, endMs: 2_500,
                               location: "1 Main St", visitNotes: "予約")
    let interval = try #require(draft.interval)
    #expect(interval.start == Date(timeIntervalSince1970: 1.0005))
    #expect(interval.end == Date(timeIntervalSince1970: 2.5))
    #expect(draft.title == "Dîner 🍜")
    #expect(draft.location == "1 Main St")
    #expect(draft.notes == "予約\n\n[Palate Export] Visit ID: 雪's-table")
    for notes in [nil, ""] {
      let empty = CalendarExport(visitID: "v", title: "", startMs: 1, endMs: 1, location: nil, visitNotes: notes)
      #expect(empty.notes == "[Palate Export] Visit ID: v")
      #expect(empty.interval?.duration == 0)
    }
  }

  @Test("Do not stage malformed export dates")
  func invalidTimes() {
    for (start, end) in [(Double.nan, 1.0), (1, .infinity), (3, 2), (-1e17, 0), (0, 1e17)] {
      let draft = CalendarExport(visitID: "id", title: "", startMs: start, endMs: end, location: nil, visitNotes: nil)
      #expect(draft.interval == nil)
    }
  }

  @Test("A failed item does not block later events, and failed commits preserve all pending receipts",
        arguments: [false, true])
  func partialRemoval(commitFails: Bool) {
    var attempted: [String] = []
    var commits = 0, resets = 0
    let ids = ["first", "failed", "absent", "last"]
    let result = CalendarRemoval(ids) { id in
      attempted.append(id)
      if id == "failed" { throw CocoaError(.fileWriteNoPermission) }
      return id == "absent" ? .absent : .pending
    } commit: {
      commits += 1
      if commitFails { throw CocoaError(.fileWriteUnknown) }
    } discard: {
      resets += 1
    }
    #expect(attempted == ids)
    #expect(commits == 1)
    #expect(resets == (commitFails ? 1 : 0))
    #expect(result.removed.sorted() == (commitFails ? ["absent"] : ["absent", "first", "last"]))
    #expect(result.failures.count == (commitFails ? 3 : 1))
  }

  @Test("Empty, absent, or denied batches never commit or discard")
  func nothingStaged() {
    for ids in [[], ["denied", "absent"]] {
      let result = CalendarRemoval(ids) { id in
        if id == "denied" { throw CocoaError(.fileWriteNoPermission) }
        return .absent
      } commit: {
        Issue.record("Unexpected commit")
      } discard: {
        Issue.record("Unexpected reset")
      }
      #expect(result.removed == ids.filter { $0 == "absent" })
      #expect(result.failures.count == ids.count - result.removed.count)
    }
  }
}
