import Foundation
import Observation
import os

@MainActor @Observable final class PalateStore {
  let signposter = OSSignposter(subsystem: "com.jonluca.palate", category: "Journal")
  let database: PalateDatabase
  private(set) var revision = 0

  init(database: PalateDatabase = PalateDatabase()) { self.database = database }

  func prepare() async throws {
    let state = signposter.beginInterval("Prepare journal", id: signposter.makeSignpostID())
    defer { signposter.endInterval("Prepare journal", state) }
    try await database.prepare()
  }

  func changed() { revision &+= 1 }

  func reset() async throws {
    try await database.reset()
    changed()
  }
}
