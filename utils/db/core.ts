import { setInstalledCatalogVersion } from "../michelin-catalog-version";
import * as SQLite from "expo-sqlite";
import { calculateDistanceMeters } from "@/data/restaurants";
import type { IgnoredLocationRecord } from "./types";
import { invalidateRestaurantIndex } from "./michelin-index";
import { dropApplicationDatabaseTables } from "./reset-core";
import { syncDefaultFoodKeywords } from "./food-keyword-sync-core";
import { CREATE_AUTOMATIC_PHOTO_DEEP_SCAN_QUEUE_SQL } from "./automatic-photo-deep-scan-queue-core";
import { CREATE_CALENDAR_ENRICHMENT_CACHE_SQL } from "./calendar-enrichment-cache-core";
import { repairLegacyVisitPhotoCounts } from "./visit-photo-count-core";
import { ensurePhotoFoodDetectionFailureCount } from "./photo-food-detection-failure-core";
import {
  ensureMichelinProviderSpatialIndex,
  invalidateMichelinProviderSpatialIndex,
  rebuildMichelinProviderSpatialIndex,
  repairMichelinProviderSpatialIndexIfNeeded,
} from "./michelin-provider-spatial-core";

// Debug timing flag - set to true to enable query timing logs
export const DEBUG_TIMING = __DEV__;

let db: SQLite.SQLiteDatabase | null = null;
let dbInitPromise: Promise<SQLite.SQLiteDatabase> | null = null;
let dbResetPromise: Promise<SQLite.SQLiteDatabase> | null = null;

const MAIN_DATABASE_OPTIONS: SQLite.SQLiteOpenOptions = {
  // Expo SQLite's default close path walks sqlite3_next_stmt() and finalizes
  // every statement it finds. R-Tree owns internal prepared statements that
  // are included in that walk and then finalized again by rtreeDisconnect(),
  // causing a native use-after-free. Let sqlite3_close() release its own
  // internal statements instead. This option is inherited by the dedicated
  // connections created by withExclusiveTransactionAsync().
  finalizeUnusedStatementsBeforeClosing: false,
};

export async function getDatabase(): Promise<SQLite.SQLiteDatabase> {
  // Reset owns publication while it is in flight. Check it before the cached
  // handle so callers cannot observe a database with a partially rebuilt schema.
  if (dbResetPromise) {
    return dbResetPromise;
  }

  // Return cached instance if already initialized
  if (db) {
    return db;
  }

  // Return existing initialization promise if in progress (prevents race conditions)
  if (dbInitPromise) {
    return dbInitPromise;
  }

  // Start initialization and cache the promise
  dbInitPromise = (async () => {
    let database: SQLite.SQLiteDatabase | null = null;

    try {
      database = await SQLite.openDatabaseAsync(
        __DEV__ ? "photo_foodie_dev.db" : "photo_foodie.db",
        MAIN_DATABASE_OPTIONS,
      );
      await initializeDatabase(database);
      // Auto-reject any pending visits within ignored locations on startup
      await rejectVisitsInIgnoredLocationsInternal(database);
      db = database;
      return database;
    } catch (error) {
      db = null;

      try {
        await database?.closeAsync();
      } catch (closeError) {
        console.warn("[DB] Failed to close database after initialization error:", closeError);
      } finally {
        dbInitPromise = null;
      }

      throw error;
    }
  })();

  return dbInitPromise;
}

async function initializeDatabase(database: SQLite.SQLiteDatabase): Promise<void> {
  // Performance PRAGMAs
  await database.execAsync(`
    PRAGMA journal_mode = WAL;
    PRAGMA busy_timeout = 5000;
    PRAGMA synchronous = NORMAL;
    PRAGMA temp_store = MEMORY;
    PRAGMA cache_size = -128000;
    PRAGMA mmap_size = 268435456;
    PRAGMA auto_vacuum = NONE;
    PRAGMA secure_delete = OFF;
    PRAGMA wal_autocheckpoint = 10000;
    PRAGMA foreign_keys = ON;
  `);

  await database.execAsync(`
    -- Michelin reference data (read-only, ~15k restaurants)
    CREATE TABLE IF NOT EXISTS michelin_restaurants (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      latitude REAL NOT NULL,
      longitude REAL NOT NULL,
      address TEXT NOT NULL DEFAULT '',
      location TEXT NOT NULL DEFAULT '',
      cuisine TEXT NOT NULL DEFAULT '',
      latestAwardYear INTEGER,
      award TEXT NOT NULL DEFAULT '',
      datasetVersion TEXT
    );

    CREATE TABLE IF NOT EXISTS app_metadata (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );
    
    -- User's confirmed restaurants (only populated when user confirms a visit)
    CREATE TABLE IF NOT EXISTS restaurants (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      latitude REAL NOT NULL,
      longitude REAL NOT NULL,
      address TEXT,
      phone TEXT,
      website TEXT,
      googlePlaceId TEXT,
      cuisine TEXT,
      priceLevel INTEGER,
      rating REAL,
      notes TEXT
    );
    
    CREATE TABLE IF NOT EXISTS visits (
      id TEXT PRIMARY KEY,
      restaurantId TEXT,
      suggestedRestaurantId TEXT,
      status TEXT NOT NULL DEFAULT 'pending',
      startTime INTEGER NOT NULL,
      endTime INTEGER NOT NULL,
      centerLat REAL NOT NULL,
      centerLon REAL NOT NULL,
      photoCount INTEGER NOT NULL DEFAULT 0,
      foodProbable INTEGER NOT NULL DEFAULT 0,
      calendarEventId TEXT,
      calendarEventTitle TEXT,
      calendarEventLocation TEXT,
      calendarEventIsAllDay INTEGER,
      notes TEXT,
      updatedAt INTEGER,
      FOREIGN KEY (restaurantId) REFERENCES restaurants(id),
      FOREIGN KEY (suggestedRestaurantId) REFERENCES michelin_restaurants(id)
    );
    
    -- Multiple suggested restaurants per visit (for when there are multiple nearby matches)
    CREATE TABLE IF NOT EXISTS visit_suggested_restaurants (
      visitId TEXT NOT NULL,
      restaurantId TEXT NOT NULL,
      distance REAL NOT NULL,
      PRIMARY KEY (visitId, restaurantId),
      FOREIGN KEY (visitId) REFERENCES visits(id) ON DELETE CASCADE,
      FOREIGN KEY (restaurantId) REFERENCES michelin_restaurants(id)
    );
    
    CREATE TABLE IF NOT EXISTS photos (
      id TEXT PRIMARY KEY,
      uri TEXT NOT NULL,
      creationTime INTEGER NOT NULL,
      latitude REAL,
      longitude REAL,
      visitId TEXT,
      foodDetected INTEGER,
      foodLabels TEXT,
      foodConfidence REAL,
      foodDetectionFailureCount INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY (visitId) REFERENCES visits(id)
    );

    ${CREATE_AUTOMATIC_PHOTO_DEEP_SCAN_QUEUE_SQL}
    ${CREATE_CALENDAR_ENRICHMENT_CACHE_SQL}
    
    CREATE INDEX IF NOT EXISTS idx_photos_creation_time ON photos(creationTime);
    CREATE INDEX IF NOT EXISTS idx_photos_visit ON photos(visitId);
    CREATE INDEX IF NOT EXISTS idx_photos_location ON photos(latitude, longitude);
    CREATE INDEX IF NOT EXISTS idx_photos_food ON photos(foodDetected);
    CREATE INDEX IF NOT EXISTS idx_visits_status ON visits(status);
    CREATE INDEX IF NOT EXISTS idx_visits_food ON visits(foodProbable);
    CREATE INDEX IF NOT EXISTS idx_visits_suggested ON visits(suggestedRestaurantId);
    CREATE INDEX IF NOT EXISTS idx_michelin_location ON michelin_restaurants(latitude, longitude);
    CREATE INDEX IF NOT EXISTS idx_visit_suggested_restaurants_visit ON visit_suggested_restaurants(visitId);
    CREATE INDEX IF NOT EXISTS idx_visit_suggested_restaurants_restaurant ON visit_suggested_restaurants(restaurantId);
    
    -- Optimized composite indexes for getPendingVisitsForReview query
    -- Covers the ranked_photos CTE: ORDER BY foodDetected, creationTime per visit
    CREATE INDEX IF NOT EXISTS idx_photos_visit_food_time ON photos(visitId, foodDetected, creationTime);

    -- Covers deterministic top-three visit previews without a per-visit temporary sort.
    CREATE INDEX IF NOT EXISTS idx_photos_visit_preview ON photos(
      visitId,
      (CASE WHEN foodDetected = 1 THEN 0 WHEN foodDetected = 0 THEN 1 ELSE 2 END),
      creationTime,
      id
    );
    
    -- Covers pending visits filter + priority ordering
    CREATE INDEX IF NOT EXISTS idx_visits_pending_priority ON visits(status, foodProbable DESC, suggestedRestaurantId, startTime DESC);
    
    -- Covers suggested restaurants lookup with distance ordering
    CREATE INDEX IF NOT EXISTS idx_visit_suggested_distance ON visit_suggested_restaurants(visitId, distance);
    
    -- Partial index for food labels query (only photos with food detected and labels)
    CREATE INDEX IF NOT EXISTS idx_photos_food_labels ON photos(visitId) WHERE foodDetected = 1 AND foodLabels IS NOT NULL;

    -- Ignored locations (user can skip/ignore locations to hide all visits there)
    CREATE TABLE IF NOT EXISTS ignored_locations (
      id TEXT PRIMARY KEY,
      latitude REAL NOT NULL,
      longitude REAL NOT NULL,
      radius REAL NOT NULL DEFAULT 100,
      name TEXT,
      createdAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_ignored_locations_coords ON ignored_locations(latitude, longitude);

    -- Composite index for status-filtered time-ordered queries (getVisits, getVisitsWithDetails)
    CREATE INDEX IF NOT EXISTS idx_visits_status_time ON visits(status, startTime DESC);

    -- Composite index for restaurant visit previews and confirmed restaurant queries
    CREATE INDEX IF NOT EXISTS idx_visits_restaurant_status_time ON visits(restaurantId, status, startTime DESC);

    -- Composite index for food-filtered time-ordered queries
    CREATE INDEX IF NOT EXISTS idx_visits_food_time ON visits(foodProbable, startTime DESC);

    -- Partial index for unvisited photos with location (getUnvisitedPhotos)
    CREATE INDEX IF NOT EXISTS idx_photos_unvisited_with_location ON photos(creationTime) 
      WHERE visitId IS NULL AND latitude IS NOT NULL AND longitude IS NOT NULL;

    -- General time index for visits (getMergeableVisits, getWrappedStats)
    CREATE INDEX IF NOT EXISTS idx_visits_time ON visits(startTime);
    CREATE INDEX IF NOT EXISTS idx_visits_calendar_event ON visits(calendarEventId);

    -- Generic external reservation import sources (Resy, future importers)
    CREATE TABLE IF NOT EXISTS reservation_import_sources (
      sourceEventId TEXT PRIMARY KEY,
      source TEXT NOT NULL,
      visitId TEXT NOT NULL,
      importedAt INTEGER NOT NULL,
      FOREIGN KEY (visitId) REFERENCES visits(id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS idx_reservation_import_sources_visit ON reservation_import_sources(visitId);

    -- Provider reservations the user dismissed from manual import review.
    CREATE TABLE IF NOT EXISTS dismissed_reservation_import_sources (
      sourceEventId TEXT PRIMARY KEY,
      dismissedAt INTEGER NOT NULL
    );

    -- Provider reservations hidden from manual review after approval or dismissal.
    -- This catches providers that emit unstable source IDs for the same reservation.
    CREATE TABLE IF NOT EXISTS reservation_import_review_exclusions (
      fingerprint TEXT PRIMARY KEY,
      source TEXT NOT NULL,
      restaurantName TEXT NOT NULL,
      visitDate TEXT NOT NULL,
      action TEXT NOT NULL,
      excludedAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_reservation_import_review_exclusions_source_date
      ON reservation_import_review_exclusions(source, visitDate);

    -- Dismissed calendar events (calendar events the user doesn't want to import)
    CREATE TABLE IF NOT EXISTS dismissed_calendar_events (
      calendarEventId TEXT PRIMARY KEY,
      dismissedAt INTEGER NOT NULL
    );

    -- Food keywords for customizable food detection
    CREATE TABLE IF NOT EXISTS food_keywords (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      keyword TEXT NOT NULL UNIQUE,
      enabled INTEGER NOT NULL DEFAULT 1,
      isBuiltIn INTEGER NOT NULL DEFAULT 0,
      createdAt INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_food_keywords_enabled ON food_keywords(enabled);
  `);

  // Migration: rotate automatic deep-scan retries fairly when a queue spans multiple batches.
  try {
    await database.execAsync(
      `ALTER TABLE automatic_photo_deep_scan_queue ADD COLUMN attemptCount INTEGER NOT NULL DEFAULT 0`,
    );
  } catch {
    // Column already exists, ignore
  }

  // Migration: Add exportedToCalendarId column to track which calendar we exported events to
  // This allows us to identify and delete exported events later
  try {
    await database.execAsync(`ALTER TABLE visits ADD COLUMN exportedToCalendarId TEXT`);
  } catch {
    // Column already exists, ignore
  }

  // Migration: Add awardAtVisit column to store the restaurant's Michelin award at the time of visit
  // This allows historical accuracy - if a restaurant was 2 stars when visited but is now 3 stars,
  // it should show as 2 stars for that visit
  try {
    await database.execAsync(`ALTER TABLE visits ADD COLUMN awardAtVisit TEXT`);
  } catch {
    // Column already exists, ignore
  }

  // Migration: Preserve repeated PhotoKit/Vision failures across scan attempts.
  await ensurePhotoFoodDetectionFailureCount(database);

  // Migration: Add allLabels column to store all classifier labels (not just food-related)
  try {
    await database.execAsync(`ALTER TABLE photos ADD COLUMN allLabels TEXT`);
  } catch {
    // Column already exists, ignore
  }

  // Migration: Add mediaType column to distinguish between photos and videos
  try {
    await database.execAsync(`ALTER TABLE photos ADD COLUMN mediaType TEXT DEFAULT 'photo'`);
  } catch {
    // Column already exists, ignore
  }

  // Migration: Add duration column for video assets
  try {
    await database.execAsync(`ALTER TABLE photos ADD COLUMN duration REAL`);
  } catch {
    // Column already exists, ignore
  }

  // Migration: Add latestAwardYear to Michelin reference rows so "current" award recency can be filtered locally
  try {
    await database.execAsync(`ALTER TABLE michelin_restaurants ADD COLUMN latestAwardYear INTEGER`);
  } catch {
    // Column already exists, ignore
  }

  // Tracks the bundled Michelin dataset imported into each reference row.
  try {
    await database.execAsync(`ALTER TABLE michelin_restaurants ADD COLUMN datasetVersion TEXT`);
  } catch {
    // Column already exists, ignore
  }

  await ensureMichelinProviderSpatialIndex(database);
  await repairLegacyVisitPhotoCounts(database);

  // Ensure built-in food keywords include the current defaults
  await syncDefaultFoodKeywords(database);
  const catalog = await database.getFirstAsync<{ value: string; bytes: number | null }>(
    `SELECT d.value, json_extract(r.value,'$.byteLength') AS bytes FROM app_metadata d LEFT JOIN app_metadata r ON r.key='michelin_catalog_receipt' AND json_extract(r.value,'$.version')=d.value WHERE d.key='michelin_dataset_version'`,
  );
  setInstalledCatalogVersion(catalog?.value ?? null, catalog?.bytes);
}

/**
 * Internal helper to reject visits within ignored locations (accepts database to avoid circular deps)
 */
export async function rejectVisitsInIgnoredLocationsInternal(database: SQLite.SQLiteDatabase): Promise<number> {
  // Get all ignored locations
  const ignoredLocations = await database.getAllAsync<IgnoredLocationRecord>(`SELECT * FROM ignored_locations`);
  if (ignoredLocations.length === 0) {
    return 0;
  }

  // Get all pending visits with their coordinates
  const pendingVisits = await database.getAllAsync<{ id: string; centerLat: number; centerLon: number }>(
    `SELECT id, centerLat, centerLon FROM visits WHERE status = 'pending'`,
  );

  if (pendingVisits.length === 0) {
    return 0;
  }

  // Find visits that fall within any ignored location (using JS distance calculation)
  const visitsToReject: string[] = [];
  for (const visit of pendingVisits) {
    for (const loc of ignoredLocations) {
      const distance = calculateDistanceMeters(visit.centerLat, visit.centerLon, loc.latitude, loc.longitude);
      if (distance <= loc.radius) {
        visitsToReject.push(visit.id);
        break; // Already matched, no need to check other locations
      }
    }
  }

  if (visitsToReject.length === 0) {
    return 0;
  }

  // Update visits to rejected by their IDs
  const placeholders = visitsToReject.map(() => "?").join(", ");
  const result = await database.runAsync(
    `UPDATE visits SET status = 'rejected' WHERE id IN (${placeholders})`,
    visitsToReject,
  );

  return result.changes;
}

// Nuke database completely - drops all tables and recreates them fresh
export async function nukeDatabase(): Promise<void> {
  // Share an active reset rather than dropping and recreating the schema twice.
  if (dbResetPromise) {
    await dbResetPromise;
    return;
  }

  // Acquire before publishing the reset promise: getDatabase() consults that
  // promise first, so acquiring afterwards would wait on this reset itself.
  const databasePromise = getDatabase();
  const resetPromise = databasePromise.then(async (database) => {
    // Initialization may have completed after reset was published. Keep the
    // ordinary caches empty until the rebuilt schema is ready for publication.
    db = null;
    dbInitPromise = null;

    try {
      // Invalidate process-local indexes before mutating their backing tables.
      // If reset fails partway through, subsequent reads take repair paths.
      invalidateRestaurantIndex();
      invalidateMichelinProviderSpatialIndex();

      await dropApplicationDatabaseTables(database);

      // Reuse the live connection so reset does not leak the previous handle.
      await initializeDatabase(database);
      db = database;
      return database;
    } catch (error) {
      db = null;
      dbInitPromise = null;

      try {
        await database.closeAsync();
      } catch (closeError) {
        console.warn("[DB] Failed to close database after reset error:", closeError);
      }

      throw error;
    }
  });

  // Publish synchronously, before reset work can start in the promise callback.
  dbResetPromise = resetPromise;
  db = null;
  dbInitPromise = null;

  try {
    await resetPromise;
  } finally {
    if (dbResetPromise === resetPromise) {
      dbResetPromise = null;
    }
  }
}

/**
 * Perform database maintenance operations to optimize performance and reclaim space.
 * Should be called after large batch operations like scanning.
 *
 * Operations:
 * - WAL checkpoint: Forces WAL file to be written to main database (using PASSIVE mode to avoid locks)
 * - ANALYZE: Updates query planner statistics for better query optimization
 *
 * Note: VACUUM is intentionally excluded from regular maintenance because:
 * - It requires exclusive database access and fails if any statements are active
 * - It's a heavy operation that rebuilds the entire database file
 * - In WAL mode with EXCLUSIVE locking, it can cause "database is locked" errors
 * - Call performFullMaintenance() separately when the app is idle for VACUUM
 */
export async function performDatabaseMaintenance(): Promise<{
  walCheckpoint: boolean;
  vacuum: boolean;
  analyze: boolean;
}> {
  const database = await getDatabase();
  const results = { walCheckpoint: false, vacuum: false, analyze: false };

  const start = DEBUG_TIMING ? performance.now() : 0;

  try {
    // Use PASSIVE checkpoint mode - it won't block and won't fail if there are active readers
    // This checkpoints as much as possible without waiting for locks
    await database.execAsync(`PRAGMA wal_checkpoint(PASSIVE);`);
    results.walCheckpoint = true;
  } catch (error) {
    console.warn("[DB] WAL checkpoint failed:", error);
  }

  try {
    // ANALYZE updates statistics used by the query planner
    // This helps SQLite choose optimal query execution plans
    await database.execAsync(`ANALYZE;`);
    results.analyze = true;
  } catch (error) {
    console.warn("[DB] ANALYZE failed:", error);
  }

  try {
    await repairMichelinProviderSpatialIndexIfNeeded(database);
  } catch (error) {
    console.warn("[DB] Michelin provider spatial maintenance failed:", error);
  }

  if (DEBUG_TIMING) {
    console.log(`[DB] performDatabaseMaintenance: ${(performance.now() - start).toFixed(2)}ms`);
  }

  return results;
}

/** Tiny automatic updates need at most a daily bounded planner refresh. */
export async function performIncrementalDatabaseMaintenance(changedPhotos: number, now = Date.now()): Promise<void> {
  if (changedPhotos === 0) {
    return;
  }
  const database = await getDatabase();
  try {
    const previous = await database.getFirstAsync<{ value: string }>(
      "SELECT value FROM app_metadata WHERE key = 'incremental_database_maintenance_at'",
    );
    const previousTime = Number(previous?.value);
    if (Number.isFinite(previousTime) && previousTime <= now && now - previousTime < 24 * 60 * 60 * 1000) {
      return;
    }
    // SQLite's PRAGMA optimize bounds analysis and selects only tables whose
    // query statistics need refreshing. Full manual scans retain ANALYZE above.
    await database.execAsync("PRAGMA optimize; PRAGMA wal_checkpoint(PASSIVE);");
    await database.runAsync(
      `INSERT INTO app_metadata (key, value) VALUES ('incremental_database_maintenance_at', ?)
       ON CONFLICT(key) DO UPDATE SET value = excluded.value`,
      [String(now)],
    );
  } catch (error) {
    // Optional planner work must not turn a durable photo update into a failed
    // scan. Leave the checkpoint unstamped so a later changed update can retry.
    console.warn("[DB] Incremental database maintenance failed:", error);
  }
}

/**
 * Perform full database maintenance including VACUUM.
 * This is a heavier operation that should only be called when the app is idle
 * and no other database operations are in progress.
 *
 * VACUUM rebuilds the database file:
 * - Reclaims space from deleted records
 * - Defragments the database for faster reads
 * - Reduces file size
 *
 * Note: This can fail with "database is locked" if called while other operations
 * are in progress. Best called on app background or after extended idle time.
 */
export async function performFullMaintenance(): Promise<{
  walCheckpoint: boolean;
  vacuum: boolean;
  analyze: boolean;
}> {
  const database = await getDatabase();
  const results = { walCheckpoint: false, vacuum: false, analyze: false };

  const start = DEBUG_TIMING ? performance.now() : 0;

  try {
    // Force WAL checkpoint with TRUNCATE mode before VACUUM
    await database.execAsync(`PRAGMA wal_checkpoint(TRUNCATE);`);
    results.walCheckpoint = true;
  } catch (error) {
    console.warn("[DB] WAL checkpoint failed:", error);
  }

  // VACUUM can renumber rowids without firing table triggers. Mark the index
  // unsafe first so a failed VACUUM or rebuild must pass deep validation before
  // the next provider read in this process.
  invalidateMichelinProviderSpatialIndex();
  try {
    await database.execAsync(`VACUUM;`);
    results.vacuum = true;
  } catch (error) {
    console.warn("[DB] VACUUM failed (this is expected if database is busy):", error);
  }

  if (results.vacuum) {
    try {
      await rebuildMichelinProviderSpatialIndex(database);
    } catch (error) {
      // The invalidation flag remains set. Provider selection will run the full
      // health/repair path before it can query the rowid-backed R-Tree.
      console.warn("[DB] VACUUM succeeded but Michelin provider spatial rebuild failed:", error);
    }
  }

  try {
    await database.execAsync(`ANALYZE;`);
    results.analyze = true;
  } catch (error) {
    console.warn("[DB] ANALYZE failed:", error);
  }

  if (DEBUG_TIMING) {
    console.log(`[DB] performFullMaintenance: ${(performance.now() - start).toFixed(2)}ms`);
  }

  return results;
}
