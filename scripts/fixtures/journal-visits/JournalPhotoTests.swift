import Foundation

enum JournalPhotoTests {
  static func run(_ db: SQLiteConnection) throws {
    func change(_ ids: [String], add: Bool = true) throws -> JournalWrite.PhotoChange {
      try db.transaction { try JournalWrite.changePhotos(db, visit: "v383", ids: ids, add: add) }
    }
    try db.execute("UPDATE photos SET latitude=40.7,longitude=-74")
    let repeated = try change(["asset1", "asset2"])
    let visit = try JournalVisitDetails.load(db, id: "v383")!
    precondition(repeated == .alreadyLinked && visit.visit.startMilliseconds > 1000)
    let missing = try change(["missing"])
    precondition(missing == .unavailable)
    let removed = try change(["asset1"], add: false)
    precondition(removed == .changed(count: 1, sourceCount: 0))
    let unassigned = try db.rows(
      "SELECT id FROM photos p WHERE \(PalateSchema.availableForGrouping)")
    precondition(unassigned.isEmpty)
    try db.execute("UPDATE photos SET visitId='v004' WHERE id='asset2'")
    let moved = try change(["asset1", "asset2"])
    precondition(moved == .changed(count: 2, sourceCount: 1))
    let exclusions = try db.rows("SELECT assetId FROM manually_unlinked_photos")
    let linked = try JournalVisitDetails.load(db, id: "v383")!
    precondition(exclusions.isEmpty && linked.visit.photoCount == 2)
    _ = try change(["asset1"], add: false)
    try db.execute("DELETE FROM photos WHERE id='asset1'")
    let orphaned = try db.rows("SELECT assetId FROM manually_unlinked_photos")
    precondition(orphaned.isEmpty)
    print("Passed photo assignment, unchanged dates, scan exclusions, reattachment and cleanup")
  }
}
