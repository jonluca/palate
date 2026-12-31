import Foundation

extension JournalWrite {
  enum PhotoEdit: Sendable { case add(Set<String>), remove(Set<String>) }
  enum PhotoChange: Equatable, Sendable {
    case alreadyLinked
    case added(Int, fromVisits: Int)
    case removed(Int)
  }

  /// Update assignments and visit counts in the same transaction. Manual removals
  /// stay out of automatic grouping until the user adds those photos again.
  static func changePhotos(_ db: SQLiteConnection, visit: String, edit: PhotoEdit) throws -> PhotoChange {
    let selection = "id IN (SELECT value FROM json_each(?2))"
    var affected: Set<String> = [visit]
    let result: PhotoChange
    switch edit {
    case .add(let ids):
      let data = try SQLValue.json(ids)
      let owners = try db.rows("SELECT visitId FROM photos WHERE id IN (SELECT value FROM json_each(?))",
        [data]) { $0.string("visitId") }
      guard owners.contains(where: { $0 != visit }) else {
        if !ids.isEmpty && owners.count == ids.count { return .alreadyLinked }
        throw StorageError("Photos must be scanned before they can be linked to a visit.")
      }
      affected.formUnion(owners.compactMap { $0 })
      try db.execute("DELETE FROM manually_unlinked_photos WHERE assetId IN (SELECT value FROM json_each(?))", [data])
      try db.execute("UPDATE photos SET visitId=?1 WHERE visitId IS NOT ?1 AND \(selection)", [.text(visit), data])
      result = .added(db.changes, fromVisits: affected.count - 1)
    case .remove(let ids):
      let args: [SQLValue] = [.text(visit), try .json(ids)]
      try db.execute(
        """
        INSERT OR IGNORE INTO manually_unlinked_photos(assetId)
        SELECT id FROM photos WHERE visitId=?1 AND \(selection)
        """, args)
      try db.execute("UPDATE photos SET visitId=NULL WHERE visitId=?1 AND \(selection)", args)
      guard db.changes > 0 else { throw StorageError("These photos are no longer linked to this visit.") }
      result = .removed(db.changes)
    }
    for id in affected {
      try db.execute(
        """
        UPDATE visits SET photoCount=p.n,foodProbable=coalesce(p.food,0),
         startTime=CASE WHEN id=?1 THEN coalesce(p.start,startTime) ELSE startTime END,
         endTime=CASE WHEN id=?1 THEN coalesce(p.end,endTime) ELSE endTime END
        FROM (SELECT count(*) n,max(foodDetected) food,min(creationTime) start,max(creationTime) end
              FROM photos WHERE visitId=?2) p WHERE id=?2
        """, [.text(visit), .text(id)])
    }
    return result
  }
}
