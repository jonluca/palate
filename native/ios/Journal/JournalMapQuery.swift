import MapKit

struct JournalMapQuery: Equatable, Sendable {
  enum Status: String, CaseIterable {
    case visited = "Visited", unvisited = "Not Visited", all = "All"
  }
  enum Award: String, CaseIterable {
    case all = "All Awards", one = "1 Star", two = "2 Stars", three = "3 Stars"
    case bib = "Bib", selected = "Selected", green = "Green"
  }

  let south, north, west, east, latitude, longitude: Double
  let status: Status
  let award: Award
  let revision: Int

  init(_ region: MKCoordinateRegion, status: Status, award: Award, revision: Int) {
    self.status = status
    self.award = award
    self.revision = revision
    latitude = region.center.latitude
    longitude = region.center.longitude
    south = max(-90, latitude - region.span.latitudeDelta / 2)
    north = min(90, latitude + region.span.latitudeDelta / 2)
    func wrap(_ n: Double) -> Double { (n + 540).truncatingRemainder(dividingBy: 360) - 180 }
    let half = region.span.longitudeDelta / 2
    west = half >= 180 ? -180 : wrap(longitude - half)
    east = half >= 180 ? 180 : wrap(longitude + half)
  }

  func results(_ db: SQLiteConnection) throws -> [JournalPlace] {
    try Task.checkCancellation()
    let wraps = west > east
    let visibleLongitude =
      wraps
      ? "(s.maximumLongitude>=?3 OR s.minimumLongitude<=?4)"
      : "(s.maximumLongitude>=?3 AND s.minimumLongitude<=?4)"
    let preciseLongitude =
      wraps
      ? "(m.longitude>=?3 OR m.longitude<=?4)" : "m.longitude BETWEEN ?3 AND ?4"
    let width = wraps ? 360 - west + east : east - west
    let height = north - south
    // A city viewport usually touches fewer pins than the user's complete visit history.
    let broadViewport = width * height > 32
    let fromVisits = status == .visited && broadViewport
    let source: String
    if fromVisits {
      // The restaurant-first covering index supplies both the grouping and confirmed count.
      source = """
        (SELECT restaurantId,count(*) n FROM visits INDEXED BY idx_visits_restaurant_status_time
         WHERE restaurantId IS NOT NULL AND status='confirmed' GROUP BY restaurantId) v
        CROSS JOIN michelin_restaurants m ON m.id=v.restaurantId
        """
    } else if width >= 270 && height >= 120 {
      // Almost the whole guide is visible. A sequential scan avoids one lookup per R-tree row.
      source = "michelin_restaurants m NOT INDEXED"
    } else {
      let includesOrigin =
        south <= 0 && north >= 0 && (wraps ? west <= 0 || east >= 0 : west <= 0 && east >= 0)
      let origin =
        includesOrigin
        ? "UNION ALL SELECT rowid FROM michelin_restaurants WHERE latitude=0 AND longitude=0" : ""
      source = """
        (SELECT restaurantRowId rid FROM michelin_restaurant_spatial_index s
         WHERE s.maximumLatitude>=?1 AND s.minimumLatitude<=?2 AND \(visibleLongitude)
         \(origin)) vp CROSS JOIN michelin_restaurants m ON m.rowid=vp.rid
        """
    }

    let confirmed = "FROM visits v WHERE v.restaurantId=m.id AND v.status='confirmed'"
    let counted = "(SELECT count(*) \(confirmed))"
    let (membership, visitCount) = switch status {
    case .visited where fromVisits: ("", "h.n")
    case .visited: ("AND EXISTS(SELECT 1 \(confirmed))", counted)
    case .unvisited: ("AND NOT EXISTS(SELECT 1 \(confirmed))", "0")
    case .all: ("", counted)
    }
    let awardFilter =
      award == .all ? "%" : "%\(award.rawValue.replacingOccurrences(of: "Stars", with: "Star"))%"
    let minimumYear = Calendar(identifier: .gregorian).component(.year, from: .now) - 1
    let clamped = max(-85.05112878, min(85.05112878, latitude))
    let centerY = log(tan(.pi / 4 + clamped * .pi / 360)) * 180 / .pi

    // For broad guide searches, retain every tie at the nearest-distance cutoff before
    // evaluating award, visit and name ordering. Small result sets can be ranked directly.
    let prune = broadViewport && !fromVisits
    let cutoff =
      prune
      ? ", cutoff AS MATERIALIZED (SELECT max(d) far FROM (SELECT dx*dx+dy*dy d FROM hits ORDER BY d LIMIT ?9))"
      : ""
    let nearest = prune ? "WHERE h.dx*h.dx+h.dy*h.dy<=(SELECT far FROM cutoff)" : ""
    let places = try db.rows(
      """
      WITH hits AS MATERIALIZED (
        SELECT m.rowid rid,min(abs(m.longitude-?5),360-abs(m.longitude-?5)) dx,
          (180.0/pi()*ln(tan(pi()/4+radians(max(-85.05112878,min(85.05112878,m.latitude)))/2))-?6) dy,
          \(fromVisits ? "v.n" : "0") n
        FROM \(source)
        WHERE \(JournalRead.active) AND m.latitude BETWEEN max(-90,?1) AND min(90,?2)
          AND m.longitude BETWEEN -180 AND 180 AND \(preciseLongitude)
          AND (m.datasetVersion GLOB 'catalog-v1-*' OR m.latestAwardYear>=?7)
          \(award == .all ? "" : "AND m.award LIKE ?8") \(membership)
      )\(cutoff)
      SELECT m.*,\(visitCount) visitCount
      FROM hits h CROSS JOIN michelin_restaurants m ON m.rowid=h.rid
      \(nearest)
      ORDER BY h.dx*h.dx+h.dy*h.dy,
        (CASE WHEN m.award LIKE '%3 Star%' THEN 300 WHEN m.award LIKE '%2 Star%' THEN 200
          WHEN m.award LIKE '%1 Star%' THEN 100 WHEN m.award LIKE '%Bib Gourmand%' THEN 60
          WHEN m.award LIKE '%Selected%' THEN 30 ELSE 0 END
          + CASE WHEN m.award LIKE '%Green Star%' THEN 10 ELSE 0 END) DESC,
        (visitCount>0) DESC,m.name COLLATE palate_locale,m.rowid LIMIT ?9
      """,
      [
        .real(south), .real(north), .real(west), .real(east), .real(longitude), .real(centerY),
        .integer(Int64(minimumYear)), .text(awardFilter), .integer(500),
      ], map: JournalPlace.init
    )
    try Task.checkCancellation()
    return places
  }
}
