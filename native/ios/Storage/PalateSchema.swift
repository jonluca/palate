// The native store opens the same schema as the Expo app in place.
enum PalateSchema {
  // The pending index and all scan scopes must use the same retry limit.
  static let foodRetryLimit = 3
  static let pendingVision = "foodDetected IS NULL AND foodDetectionFailureCount<\(foodRetryLimit)"
  static let pendingVisionIndex = """
    CREATE INDEX IF NOT EXISTS idx_photos_pending_vision ON photos(creationTime,id,visitId)
    WHERE \(PalateSchema.pendingVision)
    """

  // This additive table leaves the original photo rows readable by older clients.
  static let photoExclusions = """
    CREATE TABLE IF NOT EXISTS manually_unlinked_photos (
      assetId TEXT PRIMARY KEY NOT NULL REFERENCES photos(id) ON DELETE CASCADE
    )
    """
  // Older journals have this partial index on creationTime alone. It still
  // supports a range seek, with only ties needing a secondary sort.
  static let groupingIndex = """
    CREATE INDEX IF NOT EXISTS idx_photos_unvisited_with_location ON photos(creationTime,id)
    WHERE visitId IS NULL AND latitude IS NOT NULL AND longitude IS NOT NULL
    """
  static let availableForGrouping = """
    p.visitId IS NULL AND p.id IS NOT NULL AND typeof(p.creationTime) IN ('integer','real')
      AND p.latitude BETWEEN -90 AND 90 AND p.longitude BETWEEN -180 AND 180
      AND NOT EXISTS (SELECT 1 FROM manually_unlinked_photos e WHERE e.assetId=p.id)
    """

  static let metadata = "CREATE TABLE IF NOT EXISTS app_metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)"

  static let tables = """
    \(metadata);
    CREATE TABLE IF NOT EXISTS michelin_restaurants (
      id TEXT PRIMARY KEY, name TEXT NOT NULL,
      latitude REAL NOT NULL, longitude REAL NOT NULL,
      address TEXT NOT NULL DEFAULT '', location TEXT NOT NULL DEFAULT '', cuisine TEXT NOT NULL DEFAULT '',
      latestAwardYear INTEGER, award TEXT NOT NULL DEFAULT '', datasetVersion TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_michelin_location ON michelin_restaurants(latitude, longitude);

    CREATE TABLE IF NOT EXISTS restaurants (
      id TEXT PRIMARY KEY, name TEXT NOT NULL,
      latitude REAL NOT NULL, longitude REAL NOT NULL,
      address TEXT, phone TEXT, website TEXT, googlePlaceId TEXT,
      cuisine TEXT, priceLevel INTEGER, rating REAL, notes TEXT
    );

    CREATE TABLE IF NOT EXISTS visits (
      id TEXT PRIMARY KEY,
      restaurantId TEXT REFERENCES restaurants(id),
      suggestedRestaurantId TEXT REFERENCES michelin_restaurants(id),
      status TEXT NOT NULL DEFAULT 'pending',
      startTime INTEGER NOT NULL, endTime INTEGER NOT NULL,
      centerLat REAL NOT NULL, centerLon REAL NOT NULL,
      photoCount INTEGER NOT NULL DEFAULT 0, foodProbable INTEGER NOT NULL DEFAULT 0,
      calendarEventId TEXT, calendarEventTitle TEXT, calendarEventLocation TEXT, calendarEventIsAllDay INTEGER,
      notes TEXT, updatedAt INTEGER
    );
    CREATE INDEX IF NOT EXISTS idx_visits_status ON visits(status);
    CREATE INDEX IF NOT EXISTS idx_visits_food ON visits(foodProbable);
    CREATE INDEX IF NOT EXISTS idx_visits_suggested ON visits(suggestedRestaurantId);
    CREATE INDEX IF NOT EXISTS idx_visits_time ON visits(startTime);
    CREATE INDEX IF NOT EXISTS idx_visits_calendar_event ON visits(calendarEventId);
    CREATE INDEX IF NOT EXISTS idx_visits_pending_priority
      ON visits(status, foodProbable DESC, suggestedRestaurantId, startTime DESC);
    CREATE INDEX IF NOT EXISTS idx_visits_status_time ON visits(status, startTime DESC);
    CREATE INDEX IF NOT EXISTS idx_visits_restaurant_status_time ON visits(restaurantId, status, startTime DESC);
    CREATE INDEX IF NOT EXISTS idx_visits_food_time ON visits(foodProbable, startTime DESC);

    CREATE TABLE IF NOT EXISTS photos (
      id TEXT PRIMARY KEY, uri TEXT NOT NULL, creationTime INTEGER NOT NULL,
      latitude REAL, longitude REAL, visitId TEXT REFERENCES visits(id),
      foodDetected INTEGER, foodLabels TEXT, foodConfidence REAL,
      foodDetectionFailureCount INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS idx_photos_creation_time ON photos(creationTime);
    CREATE INDEX IF NOT EXISTS idx_photos_visit ON photos(visitId);
    CREATE INDEX IF NOT EXISTS idx_photos_location ON photos(latitude, longitude);
    CREATE INDEX IF NOT EXISTS idx_photos_food ON photos(foodDetected);
    CREATE INDEX IF NOT EXISTS idx_photos_visit_food_time ON photos(visitId, foodDetected, creationTime);
    CREATE INDEX IF NOT EXISTS idx_photos_visit_preview ON photos(
      visitId, (CASE WHEN foodDetected = 1 THEN 0 WHEN foodDetected = 0 THEN 1 ELSE 2 END), creationTime, id
    );
    CREATE INDEX IF NOT EXISTS idx_photos_food_labels ON photos(visitId)
      WHERE foodDetected = 1 AND foodLabels IS NOT NULL;
    \(groupingIndex);
    CREATE TABLE IF NOT EXISTS automatic_photo_deep_scan_queue (
      assetId TEXT PRIMARY KEY NOT NULL, attemptCount INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS visit_suggested_restaurants (
      visitId TEXT NOT NULL REFERENCES visits(id) ON DELETE CASCADE,
      restaurantId TEXT NOT NULL REFERENCES michelin_restaurants(id),
      distance REAL NOT NULL, PRIMARY KEY (visitId, restaurantId)
    );
    CREATE INDEX IF NOT EXISTS idx_visit_suggested_restaurants_visit ON visit_suggested_restaurants(visitId);
    CREATE INDEX IF NOT EXISTS idx_visit_suggested_restaurants_restaurant ON visit_suggested_restaurants(restaurantId);
    CREATE INDEX IF NOT EXISTS idx_visit_suggested_distance ON visit_suggested_restaurants(visitId, distance);

    CREATE TABLE IF NOT EXISTS calendar_enrichment_attempts (
      visitId TEXT PRIMARY KEY NOT NULL REFERENCES visits(id) ON DELETE CASCADE,
      context TEXT NOT NULL, startTime INTEGER NOT NULL, endTime INTEGER NOT NULL, checkedAt INTEGER NOT NULL
    );
    CREATE TRIGGER IF NOT EXISTS invalidate_calendar_attempt_after_suggestion_insert
    AFTER INSERT ON visit_suggested_restaurants BEGIN
      DELETE FROM calendar_enrichment_attempts WHERE visitId = NEW.visitId;
    END;
    CREATE TRIGGER IF NOT EXISTS invalidate_calendar_attempt_after_suggestion_update
    AFTER UPDATE ON visit_suggested_restaurants BEGIN
      DELETE FROM calendar_enrichment_attempts WHERE visitId IN (OLD.visitId, NEW.visitId);
    END;
    CREATE TRIGGER IF NOT EXISTS invalidate_calendar_attempt_after_suggestion_delete
    AFTER DELETE ON visit_suggested_restaurants BEGIN
      DELETE FROM calendar_enrichment_attempts WHERE visitId = OLD.visitId;
    END;

    CREATE TABLE IF NOT EXISTS ignored_locations (
      id TEXT PRIMARY KEY, latitude REAL NOT NULL, longitude REAL NOT NULL,
      radius REAL NOT NULL DEFAULT 100, name TEXT, createdAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_ignored_locations_coords ON ignored_locations(latitude, longitude);

    CREATE TABLE IF NOT EXISTS reservation_import_sources (
      sourceEventId TEXT PRIMARY KEY, source TEXT NOT NULL,
      visitId TEXT NOT NULL REFERENCES visits(id) ON DELETE CASCADE, importedAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_reservation_import_sources_visit ON reservation_import_sources(visitId);
    CREATE TABLE IF NOT EXISTS dismissed_reservation_import_sources (
      sourceEventId TEXT PRIMARY KEY, dismissedAt INTEGER NOT NULL
    );
    -- Fingerprints cover providers that change the source ID for an existing reservation.
    CREATE TABLE IF NOT EXISTS reservation_import_review_exclusions (
      fingerprint TEXT PRIMARY KEY, source TEXT NOT NULL, restaurantName TEXT NOT NULL,
      visitDate TEXT NOT NULL, action TEXT NOT NULL, excludedAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_reservation_import_review_exclusions_source_date
      ON reservation_import_review_exclusions(source, visitDate);
    CREATE TABLE IF NOT EXISTS dismissed_calendar_events (
      calendarEventId TEXT PRIMARY KEY, dismissedAt INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS food_keywords (
      id INTEGER PRIMARY KEY AUTOINCREMENT, keyword TEXT NOT NULL UNIQUE,
      enabled INTEGER NOT NULL DEFAULT 1, isBuiltIn INTEGER NOT NULL DEFAULT 0, createdAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_food_keywords_enabled ON food_keywords(enabled);
    """

  private static func validCoordinates(_ prefix: String = "") -> String {
    """
    \(prefix)latitude BETWEEN -90 AND 90 AND \(prefix)longitude BETWEEN -180 AND 180
      AND NOT (\(prefix)latitude=0 AND \(prefix)longitude=0)
    """
  }

  private static let indexPoint = """
    INSERT OR REPLACE INTO michelin_restaurant_spatial_index
      (restaurantRowId, minimumLatitude, maximumLatitude, minimumLongitude, maximumLongitude)
    """

  static let spatial = """
    CREATE INDEX IF NOT EXISTS idx_michelin_dataset_name ON michelin_restaurants(datasetVersion, name COLLATE NOCASE);
    CREATE VIRTUAL TABLE IF NOT EXISTS michelin_restaurant_spatial_index USING rtree(
      restaurantRowId, minimumLatitude, maximumLatitude, minimumLongitude, maximumLongitude
    );
    CREATE TRIGGER IF NOT EXISTS michelin_provider_spatial_insert
    AFTER INSERT ON michelin_restaurants WHEN \(validCoordinates("NEW.")) BEGIN
      \(indexPoint) VALUES (NEW.rowid, NEW.latitude, NEW.latitude, NEW.longitude, NEW.longitude);
    END;
    CREATE TRIGGER IF NOT EXISTS michelin_provider_spatial_update
    AFTER UPDATE OF latitude, longitude ON michelin_restaurants
    WHEN OLD.latitude IS NOT NEW.latitude OR OLD.longitude IS NOT NEW.longitude BEGIN
      DELETE FROM michelin_restaurant_spatial_index WHERE restaurantRowId = OLD.rowid;
      \(indexPoint) SELECT NEW.rowid, NEW.latitude, NEW.latitude, NEW.longitude, NEW.longitude
      WHERE \(validCoordinates("NEW."));
    END;
    CREATE TRIGGER IF NOT EXISTS michelin_provider_spatial_delete
    AFTER DELETE ON michelin_restaurants BEGIN
      DELETE FROM michelin_restaurant_spatial_index WHERE restaurantRowId = OLD.rowid;
    END;
    """

  // R-tree stores outward-rounded 32-bit bounds. A healthy entry encloses the source point.
  static let spatialMismatch = """
    WITH valid AS NOT MATERIALIZED (
      SELECT rowid AS id, latitude, longitude FROM michelin_restaurants WHERE \(validCoordinates())
    )
    SELECT 1 FROM valid m LEFT JOIN michelin_restaurant_spatial_index s ON s.restaurantRowId=m.id
    WHERE s.restaurantRowId IS NULL OR m.latitude NOT BETWEEN s.minimumLatitude AND s.maximumLatitude
      OR m.longitude NOT BETWEEN s.minimumLongitude AND s.maximumLongitude
      OR s.maximumLatitude-s.minimumLatitude > 0.001 OR s.maximumLongitude-s.minimumLongitude > 0.001
    UNION ALL
    SELECT 1 FROM michelin_restaurant_spatial_index s LEFT JOIN valid m ON m.id=s.restaurantRowId
    WHERE m.id IS NULL LIMIT 1
    """

  static let repairSpatial = """
    DELETE FROM michelin_restaurant_spatial_index;
    \(indexPoint) SELECT rowid, latitude, latitude, longitude, longitude
    FROM michelin_restaurants WHERE \(validCoordinates());
    """

  static let defaultKeywords = """
    ["food","drink","dish","meal","cuisine","snack","breakfast","lunch","dinner","brunch","appetizer","dessert","tableware","utensil","salad","soup","sandwich","pizza","pasta","sushi","burger","steak","chicken","fish","seafood","meat","vegetable","fruit","bread","cake","pie","biscuit","chopsticks","baked_goods","cookie","ice_cream","spoon","fork","drinking_glass","cup","chocolate","candy","beverage","coffee","tea","wine","beer","cocktail","juice","smoothie","menu","plate","bowl","restaurant","cafe","dining","table_setting","cutlery"]
    """
}
