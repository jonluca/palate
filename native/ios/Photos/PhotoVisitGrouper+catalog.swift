import Foundation

extension PhotoVisitGrouper {
  @MainActor
  static func recomputeSuggestions(store: PalateStore) async throws -> Int {
    let result = try await store.database.recomputeSuggestions()
    store.changed()
    return result
  }
}
