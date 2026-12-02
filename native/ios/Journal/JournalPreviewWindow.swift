import SwiftUI

struct JournalPreviewWindow: Equatable {
  var ids: [String] = []
  var size: CGSize = .zero
  init() {}
  init<T>(rows: [T], after index: Int, count: Int, size: CGSize, preview: KeyPath<T, [String]>) {
    // PhotoKit shares decoded frames only when the requested pixel dimensions match.
    self.size = size
    ids = rows.dropFirst(index + 1).prefix(6).filter { $0[keyPath: preview].count == count }
      .flatMap { $0[keyPath: preview].prefix(3) }
  }
}
