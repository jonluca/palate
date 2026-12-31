import Foundation

extension PalateDatabase {
  static let preferencesMigratedKey = "palateMigratedExpoPreferences"

  struct ExpoSnapshot: Decodable {
    enum Key: String, CodingKey, CaseIterable {
      case visitsFilter, reviewFoodFilter, reviewCalendarMatchesFilter, reviewRestaurantMatchesFilter
      case reviewMatchesFilter, reviewStarFilter, googleMapsApiKey, selectedCalendarIds
      case reviewFiltersCollapsed, hasCompletedOnboarding, hasCompletedInitialScan
      case hasSeenAddPhotosAlert, hideUndoBar, fastAnimations
    }

    private enum Root: CodingKey { case state }
    var flags: [Key: Bool] = [:]
    var strings: [Key: String] = [:]
    var calendars: [String]?

    init(from decoder: Decoder) throws {
      let root = try decoder.container(keyedBy: Root.self)
      let state = try root.nestedContainer(keyedBy: Key.self, forKey: .state)
      // One obsolete or malformed field must not block opening the whole journal.
      for key in Key.allCases {
        switch key {
        case .selectedCalendarIds: calendars = try? state.decode([String].self, forKey: key)
        case .reviewRestaurantMatchesFilter:
          strings[key] = (try? state.decode(String.self, forKey: key))
            ?? (try? state.decode(String.self, forKey: .reviewMatchesFilter))
        case .reviewMatchesFilter: continue // 1.0.1 alias, never a native preference
        case .visitsFilter, .reviewFoodFilter, .reviewCalendarMatchesFilter, .reviewStarFilter, .googleMapsApiKey:
          strings[key] = try? state.decode(String.self, forKey: key)
        case .reviewFiltersCollapsed, .hasCompletedOnboarding, .hasCompletedInitialScan,
             .hasSeenAddPhotosAlert, .hideUndoBar, .fastAnimations:
          flags[key] = try? state.decode(Bool.self, forKey: key)
        }
      }
    }

    func save(to defaults: UserDefaults, preserving existing: Set<String>) {
      for (key, value) in flags where !existing.contains(key.rawValue) { defaults.set(value, forKey: key.rawValue) }
      for (key, value) in strings where !existing.contains(key.rawValue) { defaults.set(value, forKey: key.rawValue) }
      if let calendars, !existing.contains("selectedCalendarIds") { defaults.set(calendars, forKey: "selectedCalendarIds") }
    }
  }

  func migratePreferences(_ journal: Journal) throws {
    let defaults = UserDefaults.standard
    let appDomain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    // Registration defaults from SwiftUI aren't persisted user choices.
    let native = defaults.persistentDomain(forName: appDomain) ?? [:]
    var onboarding = native["hasCompletedOnboarding"] as? Bool
    var scan = native["hasCompletedInitialScan"] as? Bool
    let migrated = defaults.bool(forKey: Self.preferencesMigratedKey)
    let file = journal.url.deletingLastPathComponent().appendingPathComponent("ExpoSQLiteStorage")
    if !migrated, FileManager.default.fileExists(atPath: file.path) {
      let legacy = try SQLiteConnection(url: file, readOnly: true)
      let key = journal.url.lastPathComponent.contains("_dev") ? "app-store-dev" : "app-store"
      if try legacy.hasRow("SELECT 1 FROM sqlite_master WHERE type='table' AND name='storage'"),
        let text = try legacy.first("SELECT value FROM storage WHERE key=?", [.text(key)])?.string("value")
      {
        let state = try JSONDecoder().decode(ExpoSnapshot.self, from: Data(text.utf8))
        state.save(to: defaults, preserving: Set(native.keys))
        onboarding = onboarding ?? state.flags[.hasCompletedOnboarding]
        scan = scan ?? state.flags[.hasCompletedInitialScan]
      }
    }
    if onboarding == nil || scan == nil {
      let journalExists =
        try journal.db.hasRow(
          """
          SELECT 1 WHERE EXISTS(SELECT 1 FROM visits)
            OR EXISTS(SELECT 1 FROM app_metadata WHERE key='photo_library_change_checkpoint'
              AND CASE WHEN json_valid(value) THEN json_type(value,'$.token')='text'
                AND length(trim(json_extract(value,'$.token')))>0 ELSE 0 END)
          """
        )
      // Record an empty journal's incomplete state before the first scan can write partial visits.
      if onboarding == nil { defaults.set(journalExists, forKey: "hasCompletedOnboarding") }
      if scan == nil {
        defaults.set(journalExists && onboarding != false, forKey: "hasCompletedInitialScan")
      }
    }
    if !migrated { defaults.set(true, forKey: Self.preferencesMigratedKey) }
  }
}
