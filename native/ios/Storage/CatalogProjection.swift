// This projection preserves the canonical Michelin IDs and historical award tags used by existing visits.
enum CatalogProjection {
  // JS parseFloat accepts a numeric prefix after these whitespace characters.
  // SQLite also maps non-numeric strings to zero, which would add spurious pins.
  private static let whitespace = """
    char(9,10,11,12,13,32,160,5760,8192,8193,8194,8195,8196,8197,8198,
         8199,8200,8201,8202,8232,8233,8239,8287,12288,65279)
    """

  private static func numeric(_ column: String) -> String {
    """
    (\(column) GLOB '[0-9]*' OR \(column) GLOB '.[0-9]*'
      OR \(column) GLOB '[+-][0-9]*' OR \(column) GLOB '[+-].[0-9]*')
    """
  }

  static let sql = """
    WITH raw_source AS (
      SELECT r.id,r.name,r.address,r.location,r.cuisine,
        CASE WHEN current.restaurant_id IS NOT NULL THEN current.distinction ELSE a.distinction END AS latest_distinction,
        a.year AS latest_year,
        CASE WHEN current.restaurant_id IS NOT NULL THEN current.green_star ELSE a.green_star END AS has_green_star,
        current.restaurant_id IS NOT NULL AS is_active,
        ltrim(r.latitude, \(whitespace)) AS latitude_text,
        ltrim(r.longitude, \(whitespace)) AS longitude_text
      FROM catalog.restaurants r
      LEFT JOIN catalog.restaurant_awards a ON a.id=(
        SELECT id FROM catalog.restaurant_awards WHERE restaurant_id=r.id ORDER BY year DESC LIMIT 1
      )
      LEFT JOIN catalog.current_listings current ON current.restaurant_id = r.id AND r.active = 1
    ), parsed_source AS (
      SELECT *, CAST(latitude_text AS REAL) AS latitude, CAST(longitude_text AS REAL) AS longitude,
        COALESCE(latest_distinction, '') AS distinction,
        CASE typeof(has_green_star)
          WHEN 'null' THEN 0
          WHEN 'text' THEN length(has_green_star) != 0
          WHEN 'blob' THEN 1
          ELSE has_green_star != 0
        END AS green
      FROM raw_source WHERE \(numeric("latitude_text")) AND \(numeric("longitude_text"))
    )
    INSERT INTO michelin_restaurants
      (id, name, latitude, longitude, address, location, cuisine, latestAwardYear, award, datasetVersion)
    SELECT 'michelin-' || CAST(id AS TEXT), COALESCE(name, ''), latitude, longitude,
      address, location, cuisine, latest_year,
      CASE WHEN NOT green THEN distinction
           WHEN distinction = '' THEN 'Green Star'
           ELSE distinction || ', Green Star' END,
      CASE WHEN is_active THEN ?1 ELSE 'historical-' || ?1 END
    FROM parsed_source
    WHERE latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180
      AND NOT (latitude = 0 AND longitude = 0)
    ON CONFLICT(id) DO UPDATE SET
      (name, latitude, longitude, address, location, cuisine, latestAwardYear, award, datasetVersion) =
      (excluded.name, excluded.latitude, excluded.longitude, excluded.address, excluded.location,
       excluded.cuisine, excluded.latestAwardYear, excluded.award, excluded.datasetVersion)
    """
}
