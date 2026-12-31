import AppKit
import EventKit
import Foundation
import Photos

/// Run the manual library scan on a fresh journal, without UI, network downloads or analytics.
/// Print only aggregate timings and counts. The launch script removes the journal on exit.
@main @MainActor
struct LibraryScanBenchmark {
  private static let directory = Bundle.main.bundleURL.deletingLastPathComponent()
  private let start = ContinuousClock.now

  private func report(_ message: String) {
    let elapsed = start.duration(to: .now) / .seconds(1)
    print(String(format: "%8.3f s  ", elapsed) + message)
    fflush(nil)
  }

  static func main() {
    let app = NSApplication.shared
    Task {
      do {
        try await startBenchmark()
        try Data().write(to: directory.appendingPathComponent("complete"), options: .atomic)
        exit(0)
      } catch {
        print("Scan failed (\(type(of: error))).")
        exit(1)
      }
    }
    app.run()
  }

  private static func startBenchmark() async throws {
    if CommandLine.arguments.dropFirst() == ["--check"] {
      let photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      let events = EKEventStore.authorizationStatus(for: .event)
      print("PhotoKit full access", photos == .notDetermined ? "not requested for this build" : String(photos == .authorized))
      print("EventKit full access", events == .notDetermined ? "not requested for this build" : String(events == .fullAccess))
      return
    }
    guard CommandLine.arguments.count == 1 else {
      print("Usage: scripts/benchmark-library-scan.sh [--check]")
      exit(2)
    }
    guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
      print("The full benchmark needs Photos access.")
      exit(1)
    }
    let calendar = PalateCalendar.shared
    if !PalateCalendar.authorized { _ = try await calendar.request() }
    guard PalateCalendar.authorized else {
      print("The full benchmark needs Calendar access.")
      exit(1)
    }
    try await Self().run(calendar)
  }

  private func run(_ calendar: PalateCalendar) async throws {
    let journal = Self.directory.appendingPathComponent("Journal")
    let database = PalateDatabase(documentsURL: journal, resourcesURL: Self.directory)
    let store = PalateStore(database: database)
    report("Starting fresh journal")
    _ = try await database.catalogVersion()
    report("Guide ready")
    let count = try await PhotoLibraryReader.libraryCount()
    report("Library count \(count)")
    let info = try await PhotoMetadataScanner().ingest(database: database) { done, total in
      if done % 8192 == 0 { await report("Read \(done)/\(total) assets") }
    }
    report("Saved \(info.inserted) assets")
    _ = try await PhotoVisitGrouper.run(database: database)
    report("Grouped visits")
    try await calendar.enrich(store: store, requestPermission: false) { update in
      switch update.stage {
      case .reading(let done, let total) where done == total:
        report("Read \(total) EventKit ranges")
      case .saving: report("Ranked calendar matches")
      default: break
      }
    }
    try await database.write { db in
      try db.execute("DELETE FROM app_metadata WHERE key=?", [.text(PhotoMetadataScanner.groupingCheckpoint)])
    }
    report("Saved calendar results")
    let result = try await PhotoFoodAnalyzer().analyze(database: database, scope: .localLibrary) { done, total in
      if done % 1024 == 0 || done == total { await report("Processed \(done)/\(total) photos") }
    }
    try await database.write { try $0.execute("PRAGMA main.optimize") }
    report("Scan finished")
    let counts = try await database.read {
      try $0.first("SELECT count(*) n, count(calendarEventId) linked FROM visits")
    }
    print("Visits \(counts?.int("n") ?? 0), linked \(counts?.int("linked") ?? 0)")
    print("Classified \(result.analyzed), food \(result.food), unavailable or failed \(result.failed)")
  }
}
