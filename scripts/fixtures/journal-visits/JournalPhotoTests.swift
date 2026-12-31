import Foundation

enum JournalPhotoTests {
  static func run(_ db: SQLiteConnection) throws {
    func change(_ edit: JournalWrite.PhotoEdit) throws -> JournalWrite.PhotoChange {
      try db.transaction { try JournalWrite.changePhotos(db, visit: "v383", edit: edit) }
    }
    try db.execute("UPDATE photos SET latitude=40.7,longitude=-74")
    let repeated = try change(.add(["asset1", "asset2"]))
    let visit = try JournalVisitDetails.load(db, id: "v383")!
    precondition(repeated == .alreadyLinked && visit.visit.startMilliseconds > 1000)
    for edit in [JournalWrite.PhotoEdit.add(["missing"]), .add(["asset1", "missing"]), .remove(["missing"])] {
      do {
        _ = try change(edit)
        preconditionFailure("Accepted an unavailable selection")
      } catch is StorageError {}
    }
    let removed = try change(.remove(["asset1"]))
    precondition(removed == .removed(1))
    let unassigned = try db.rows(
      "SELECT id FROM photos p WHERE \(PalateSchema.availableForGrouping)")
    precondition(unassigned.isEmpty)
    try db.execute("UPDATE photos SET visitId='v004' WHERE id='asset2'")
    let moved = try change(.add(["asset1", "asset2"]))
    precondition(moved == .added(2, fromVisits: 1))
    let exclusions = try db.rows("SELECT assetId FROM manually_unlinked_photos")
    let linked = try JournalVisitDetails.load(db, id: "v383")!
    precondition(exclusions.isEmpty && linked.visit.photoCount == 2)
    _ = try change(.remove(["asset1"]))
    try db.execute("DELETE FROM photos WHERE id='asset1'")
    let orphaned = try db.rows("SELECT assetId FROM manually_unlinked_photos")
    precondition(orphaned.isEmpty)
    print("Passed photo assignment, unchanged dates, scan exclusions, reattachment and cleanup")
  }
}
