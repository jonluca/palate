import Foundation

extension JournalWrite {
  enum PhotoChange: Equatable, Sendable {
    case unavailable
    case alreadyLinked
    case changed(count: Int, sourceCount: Int)
  }

  /// Run in the same transaction as the visit counts. An explicitly removed
  /// photo stays out of automatic grouping until the user adds it again.
  static func changePhotos(_ db: SQLiteConnection, visit: String, ids: [String], add: Bool) throws
    -> PhotoChange
  {
    let data = SQLValue.text(String(decoding: try JSONEncoder().encode(ids), as: UTF8.self))
    let selection = "id IN (SELECT value FROM json_each(?2))"
    let args: [SQLValue] = [.text(visit), data]
    let matches = try db.rows(
      "SELECT visitId, visitId IS ?1 linked FROM photos WHERE \(selection)", args)
    let changed = matches.filter { ($0.int("linked") == 1) != add }
    guard !changed.isEmpty else {
      return add && !matches.isEmpty && matches.count == Set(ids).count
        ? .alreadyLinked : .unavailable
    }

    if add {
      try db.execute(
        "DELETE FROM manually_unlinked_photos WHERE assetId IN (SELECT value FROM json_each(?))",
        [data])
      try db.execute("UPDATE photos SET visitId=?1 WHERE visitId IS NOT ?1 AND \(selection)", args)
    } else {
      try db.execute(
        """
        INSERT OR IGNORE INTO manually_unlinked_photos(assetId)
        SELECT id FROM photos WHERE visitId=?1 AND \(selection)
        """, args)
      try db.execute("UPDATE photos SET visitId=NULL WHERE visitId=?1 AND \(selection)", args)
    }
    var affected = Set(changed.compactMap { $0.string("visitId") })
    affected.insert(visit)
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
    return .changed(count: changed.count, sourceCount: affected.count - 1)
  }
}
