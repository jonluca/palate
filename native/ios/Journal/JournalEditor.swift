import SwiftUI

/// Commit first so dismissed sheets and inline edits both preserve the draft on failure.
@MainActor struct JournalEditor: DynamicProperty {
  @Environment(PalateStore.self) var store
  @Environment(\.dismiss) var dismiss
  @State private(set) var saving = false
  @State var error: String?
  var alert: JournalErrorModifier { .init(message: $error) }

  func save(event: PalateReporting.Event? = nil, _ write: @escaping @Sendable (SQLiteConnection) throws -> Void) {
    update(write) {
      if let event { PalateReporting.event(event) }
      dismiss()
    }
  }

  func update(_ write: @escaping @Sendable (SQLiteConnection) throws -> Void, then success: @escaping () -> Void) {
    guard !saving else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        try await store.database.write(write)
        store.changed()
        success()
      } catch { self.error = error.localizedDescription }
    }
  }
}
