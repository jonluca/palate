import Foundation

extension PalateDatabase {
  static let preferenceKeys = [
    "visitsFilter", "reviewFoodFilter", "reviewCalendarMatchesFilter",
    "reviewRestaurantMatchesFilter",
    "reviewStarFilter", "reviewFiltersCollapsed", "hasCompletedOnboarding",
    "hasCompletedInitialScan", "googleMapsApiKey",
    "selectedCalendarIds", "hasSeenAddPhotosAlert", "hideUndoBar", "fastAnimations",
  ]
  static let preferencesMigratedKey = "palateMigratedExpoPreferences"

  func migratePreferences() throws {
    let defaults = UserDefaults.standard
    guard let databaseURL else { return }
    let migrated = defaults.bool(forKey: Self.preferencesMigratedKey)
    let appDomain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    // Registration defaults from SwiftUI aren't persisted user choices.
    var native = defaults.persistentDomain(forName: appDomain) ?? [:]
    if migrated, native["hasCompletedInitialScan"] != nil, native["hasCompletedOnboarding"] != nil {
      return
    }
    let file = databaseURL.deletingLastPathComponent().appendingPathComponent("ExpoSQLiteStorage")
    if !migrated, FileManager.default.fileExists(atPath: file.path) {
      let legacy = try SQLiteConnection(url: file, readOnly: true)
      let key = databaseURL.lastPathComponent.contains("_dev") ? "app-store-dev" : "app-store"
      let hasTable = try !legacy.rows(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='storage'"
      ).isEmpty
      if hasTable,
        let text = try legacy.rows("SELECT value FROM storage WHERE key=?", [.text(key)]).first?
          .string("value")
      {
        guard let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let values = json["state"] as? [String: Any]
        else {
          throw StorageError("Cannot read the existing Palate preferences.")
        }
        for key in Self.preferenceKeys where native[key] == nil {
          // 1.0.1 originally called the restaurant match toggle reviewMatchesFilter.
          let value =
            values[key]
            ?? (key == "reviewRestaurantMatchesFilter" ? values["reviewMatchesFilter"] : nil)
          guard let value, !(value is NSNull) else { continue }
          defaults.set(value, forKey: key)
          native[key] = value
        }
      }
    }
    let onboarding = native["hasCompletedOnboarding"] as? Bool
    let scan = native["hasCompletedInitialScan"] as? Bool
    if onboarding == nil || scan == nil {
      let db = try open()
      let journalExists =
        try db.rows(
          """
          SELECT 1 WHERE EXISTS(SELECT 1 FROM visits)
            OR EXISTS(SELECT 1 FROM app_metadata WHERE key='photo_library_change_checkpoint'
              AND CASE WHEN json_valid(value) THEN json_type(value,'$.token')='text'
                AND length(trim(json_extract(value,'$.token')))>0 ELSE 0 END)
          """
        ).first != nil
      // Record an empty journal's incomplete state before the first scan can write partial visits.
      if onboarding == nil { defaults.set(journalExists, forKey: "hasCompletedOnboarding") }
      if scan == nil {
        defaults.set(journalExists && onboarding != false, forKey: "hasCompletedInitialScan")
      }
    }
    if !migrated { defaults.set(true, forKey: Self.preferencesMigratedKey) }
  }
}
