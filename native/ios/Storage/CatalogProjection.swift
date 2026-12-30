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
      SELECT
        *,
        CAST(latitude_text AS REAL) AS parsed_latitude,
        CAST(longitude_text AS REAL) AS parsed_longitude
      FROM raw_source
      WHERE \(numeric("latitude_text")) AND \(numeric("longitude_text"))
    ), importable AS (
      SELECT *
      FROM parsed_source
      WHERE parsed_latitude BETWEEN -90.0 AND 90.0
        AND parsed_longitude BETWEEN -180.0 AND 180.0
        AND NOT (parsed_latitude = 0.0 AND parsed_longitude = 0.0)
    )
    INSERT INTO michelin_restaurants
      (id, name, latitude, longitude, address, location, cuisine, latestAwardYear, award, datasetVersion)
    SELECT
      'michelin-' || CAST(id AS TEXT),
      COALESCE(name, ''),
      parsed_latitude,
      parsed_longitude,
      address,
      location,
      cuisine,
      latest_year,
      CASE
        WHEN CASE typeof(has_green_star)
          WHEN 'null' THEN 0
          WHEN 'text' THEN length(has_green_star) != 0
          WHEN 'blob' THEN 1
          ELSE has_green_star != 0
        END THEN
          CASE
            WHEN COALESCE(latest_distinction, '') != '' THEN latest_distinction || ', Green Star'
            ELSE 'Green Star'
          END
        ELSE COALESCE(latest_distinction, '')
      END,
      CASE WHEN is_active THEN ?1 ELSE 'historical-' || ?1 END
    FROM importable
    WHERE TRUE
    ON CONFLICT(id) DO UPDATE SET
      name = excluded.name,
      latitude = excluded.latitude,
      longitude = excluded.longitude,
      address = excluded.address,
      location = excluded.location,
      cuisine = excluded.cuisine,
      latestAwardYear = excluded.latestAwardYear,
      award = excluded.award,
      datasetVersion = excluded.datasetVersion
    """
}
