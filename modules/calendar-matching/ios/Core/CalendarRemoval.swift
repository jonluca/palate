import Foundation

struct CalendarRemoval {
  enum Stage { case absent, pending }

  private(set) var removed: [String] = []
  private(set) var failures: [String] = []

  init(_ ids: [String], stage: (String) throws -> Stage, commit: () throws -> Void, discard: () -> Void) {
    var pending: [String] = []
    for id in ids {
      do {
        switch try stage(id) {
        case .absent: removed.append(id)
        case .pending: pending.append(id)
        }
      } catch { failures.append(error.localizedDescription) }
    }
    guard !pending.isEmpty else { return }
    do {
      try commit()
      removed += pending
    } catch {
      discard()
      // Only absent events are safe to unlink if the commit failed.
      failures += Array(repeating: error.localizedDescription, count: pending.count)
    }
  }
}
