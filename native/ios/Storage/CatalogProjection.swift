// This projection preserves the canonical Michelin IDs and historical award tags used by existing visits.
enum CatalogProjection {
  static let sql = """
    WITH latest_years AS (
      SELECT restaurant_id, MAX(year) AS max_year
      FROM catalog.restaurant_awards
      GROUP BY restaurant_id
    ), latest_awards AS (
      SELECT award.*
      FROM catalog.restaurant_awards award
      INNER JOIN latest_years latest
        ON award.restaurant_id = latest.restaurant_id
       AND award.year = latest.max_year
    ), raw_source AS (
      SELECT
        r.id,
        r.name,
        r.address,
        r.location,
        r.cuisine,
        CASE WHEN current.restaurant_id IS NOT NULL THEN current.distinction ELSE a.distinction END AS latest_distinction,
        a.year AS latest_year,
        CASE WHEN current.restaurant_id IS NOT NULL THEN current.green_star ELSE a.green_star END AS has_green_star,
        current.restaurant_id IS NOT NULL AS is_active,
        ltrim(CAST(r.latitude AS TEXT), char(9) || char(10) || char(11) || char(12) || char(13) || char(32)
      || char(160) || char(5760) || char(8192) || char(8193) || char(8194) || char(8195)
      || char(8196) || char(8197) || char(8198) || char(8199) || char(8200) || char(8201)
      || char(8202) || char(8232) || char(8233) || char(8239) || char(8287) || char(12288)
      || char(65279)) AS latitude_text,
        ltrim(CAST(r.longitude AS TEXT), char(9) || char(10) || char(11) || char(12) || char(13) || char(32)
      || char(160) || char(5760) || char(8192) || char(8193) || char(8194) || char(8195)
      || char(8196) || char(8197) || char(8198) || char(8199) || char(8200) || char(8201)
      || char(8202) || char(8232) || char(8233) || char(8239) || char(8287) || char(12288)
      || char(65279)) AS longitude_text
      FROM catalog.restaurants r
      LEFT JOIN latest_awards a ON r.id = a.restaurant_id
      LEFT JOIN catalog.current_listings current ON current.restaurant_id = r.id AND r.active = 1
      WHERE r.latitude IS NOT NULL
        AND r.longitude IS NOT NULL
        AND r.latitude != ''
        AND r.longitude != ''
    ), parsed_source AS (
      SELECT
        *,
        CAST(latitude_text AS REAL) AS parsed_latitude,
        CAST(longitude_text AS REAL) AS parsed_longitude
      FROM raw_source
      WHERE (
        substr(latitude_text, 1, 1) BETWEEN '0' AND '9'
        OR (
          substr(latitude_text, 1, 1) = '.'
          AND substr(latitude_text, 2, 1) BETWEEN '0' AND '9'
        )
        OR (
          substr(latitude_text, 1, 1) IN ('+', '-')
          AND (
            substr(latitude_text, 2, 1) BETWEEN '0' AND '9'
            OR (
              substr(latitude_text, 2, 1) = '.'
              AND substr(latitude_text, 3, 1) BETWEEN '0' AND '9'
            )
          )
        )
      )
        AND (
        substr(longitude_text, 1, 1) BETWEEN '0' AND '9'
        OR (
          substr(longitude_text, 1, 1) = '.'
          AND substr(longitude_text, 2, 1) BETWEEN '0' AND '9'
        )
        OR (
          substr(longitude_text, 1, 1) IN ('+', '-')
          AND (
            substr(longitude_text, 2, 1) BETWEEN '0' AND '9'
            OR (
              substr(longitude_text, 2, 1) = '.'
              AND substr(longitude_text, 3, 1) BETWEEN '0' AND '9'
            )
          )
        )
      )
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
      WHEN 'integer' THEN has_green_star != 0
      WHEN 'real' THEN has_green_star != 0
      WHEN 'text' THEN length(has_green_star) != 0
      WHEN 'blob' THEN 1
      ELSE 0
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
