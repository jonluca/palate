import BatchAssetInfoCore
import Foundation
import Observation
import Photos
import os

@MainActor @Observable
final class PhotoScanCoordinator {
  enum Activity: Equatable { case idle, manual, automatic, vision, keywords, resetting }
  private(set) var activity: Activity = .idle
  private(set) var detail = ""
  private(set) var fraction: Double?
  private(set) var pace: String?
  private(set) var message: String?
  private(set) var failure: String?
  private(set) var refreshInterrupted = false
  private(set) var finishedScan = false
  private(set) var visionVisitID: String?
  private(set) var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite) {
    didSet {
      guard authorization != oldValue else { return }
      libraryCount = nil
      PhotoAssetThumbnailStore.shared.clearCaches()
    }
  }
  private(set) var libraryCount: Int?
  private(set) var pendingCount: Int?
  var isWorking: Bool { activity != .idle }
  var hasAccess: Bool { authorization == .authorized || authorization == .limited }

  @ObservationIgnored private let scanner = PhotoMetadataScanner()
  @ObservationIgnored private let analyzer = PhotoFoodAnalyzer()
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var observer: PhotoLibraryObserver?
  @ObservationIgnored private weak var activeStore: PalateStore?
  @ObservationIgnored private var refreshPending = false
  @ObservationIgnored private var automaticPaused = false
  @ObservationIgnored private var timedPhase: String?
  @ObservationIgnored private var phaseStart = Date()
  @ObservationIgnored private var phaseBaseline = 0

  func updateCounts(store: PalateStore) async {
    authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if hasAccess {
      let access = authorization
      let count = try? await PhotoLibraryReader.read {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = .typeUserLibrary
        options.predicate = NSPredicate(format: "mediaType IN %@", [1, 2])
        return PHAsset.fetchAssets(with: options).count
      }
      if !Task.isCancelled, authorization == access { libraryCount = count }
    }
    if !Task.isCancelled { await updatePendingCount(store: store) }
  }

  func updatePendingCount(store: PalateStore) async {
    do { pendingCount = try await PhotoFoodAnalyzer.pendingCount(store.database) } catch {
      failure = error.localizedDescription
    }
  }

  func prepareScreen() {
    if !isWorking {
      finishedScan = false
      failure = nil
      message = nil
    }
  }

  func requestAccess(store: PalateStore) async {
    authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    await updateCounts(store: store)
  }

  func refreshIfAuthorized(store: PalateStore) {
    authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard hasAccess else {
      suspendAutomaticRefresh()
      return
    }
    activeStore = store
    automaticPaused = false
    if observer == nil {
      let changes = PhotoLibraryObserver { [weak self] in
        Task { @MainActor in self?.scheduleRefresh() }
      }
      observer = changes
      PHPhotoLibrary.shared().register(changes)
    }
    scheduleRefresh()
  }

  func suspendAutomaticRefresh() {
    activeStore = nil
    refreshPending = false
    if activity == .automatic { work?.cancel() }
    if let observer {
      PHPhotoLibrary.shared().unregisterChangeObserver(observer)
      self.observer = nil
    }
  }

  func scan(store: PalateStore, initial: Bool) {
    guard !isWorking else { return }
    automaticPaused = false
    start(.manual, store: store) { [self] in
      authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      guard hasAccess else { throw PhotoScanError.permission }
      try Task.checkCancellation()
      if libraryCount == nil { await updateCounts(store: store) }
      try await runScan(store: store, initial: initial, automatic: false)
      finishedScan = true
    }
  }

  func analyze(store: PalateStore, visitID: String? = nil, completesScan: Bool = false) {
    guard !isWorking else { return }
    start(.vision, store: store) { [self] in
      authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      guard hasAccess else { throw PhotoScanError.permission }
      try await runVision(store: store, scope: visitID.map(PhotoFoodAnalyzer.Scope.visit) ?? .all)
      finishedScan = completesScan
    }
    visionVisitID = visitID
  }

  func withKeywordChanges(_ operation: @MainActor () async throws -> Void) async throws {
    guard !isWorking else { throw PhotoScanError.busy }
    activity = .keywords
    detail = "Updating food keywords…"
    defer {
      activity = .idle
      if refreshPending { scheduleRefresh() }
    }
    try await operation()
  }

  func cancel() {
    if activity == .automatic {
      automaticPaused = true
      refreshPending = false
    }
    work?.cancel()
  }

  func retryRefresh() {
    automaticPaused = false
    scheduleRefresh()
  }

  func dismissRefreshError() { refreshInterrupted = false }

  func resetJournal(store: PalateStore) async throws {
    guard !isWorking, store.dataOperations == 0 else {
      throw StorageError("Finish the current scan or data operation before resetting.")
    }
    let resumeOnFailure = activeStore != nil
    suspendAutomaticRefresh()
    activity = .resetting
    do {
      try await PalateCalendar.shared.resetJournal(store: store)
    } catch {
      activity = .idle
      if resumeOnFailure { refreshIfAuthorized(store: store) }
      throw error
    }
    suspendAutomaticRefresh()
    activity = .idle
    visionVisitID = nil
    detail = ""
    fraction = nil
    pace = nil
    timedPhase = nil
    message = nil
    failure = nil
    refreshInterrupted = false
    finishedScan = false
    libraryCount = nil
    pendingCount = nil
  }

  private func scheduleRefresh() {
    guard let activeStore, !automaticPaused else { return }
    guard !isWorking else {
      refreshPending = true
      return
    }
    refreshPending = false
    start(.automatic, store: activeStore) { [self] in
      try await runScan(store: activeStore, initial: false, automatic: true)
    }
  }

  private func start(
    _ activity: Activity, store: PalateStore,
    operation: @escaping @MainActor () async throws -> Void
  ) {
    self.activity = activity
    visionVisitID = nil
    timedPhase = nil
    pace = nil
    fraction = nil
    failure = nil
    refreshInterrupted = false
    message = nil
    if activity != .automatic { finishedScan = false }
    detail = activity == .automatic ? "Checking saved photos…" : "Opening Photos…"
    work = Task { [weak self] in
      guard let self else { return }
      do { try await operation() } catch is CancellationError {
        message = "Scan paused. Saved progress is ready to resume."
      } catch {
        failure = error.localizedDescription
        if activity == .automatic, case PhotoScanError.libraryUnresponsive = error {
          refreshInterrupted = true
          automaticPaused = true
          refreshPending = false
        }
      }
      if !Task.isCancelled && failure == nil {
        pendingCount = try? await PhotoFoodAnalyzer.pendingCount(store.database)
      }
      work = nil
      self.activity = .idle
      if refreshPending { scheduleRefresh() }
    }
  }

  private func runScan(store: PalateStore, initial: Bool, automatic: Bool) async throws {
    try Task.checkCancellation()
    let state = store.signposter.beginInterval("Photo scan", id: store.signposter.makeSignpostID())
    defer { store.signposter.endInterval("Photo scan", state) }
    let database = store.database
    var createdVisits = 0
    if !automatic { PalateReporting.event("scan_started") }
    if automatic {
      let repaired = try await database.write { db in
        try Task.checkCancellation()
        // Earlier releases could finish a Vision page before synchronizing the visit summaries.
        let dirty =
          try db.hasRow(
            "SELECT 1 FROM app_metadata WHERE key='automatic_photo_food_sync_required' AND value='1'"
          )
        if dirty {
          try db.execute(
            "UPDATE visits SET foodProbable=EXISTS(SELECT 1 FROM photos WHERE visitId=visits.id AND foodDetected=1)"
          )
          try db.execute("DELETE FROM app_metadata WHERE key='automatic_photo_food_sync_required'")
        }
        try db.execute(
          """
          DELETE FROM automatic_photo_deep_scan_queue WHERE NOT EXISTS (
              SELECT 1 FROM photos p LEFT JOIN visits v ON v.id=p.visitId WHERE p.id=assetId
              AND \(PalateSchema.pendingVision) AND (v.status IS NULL OR v.status!='rejected'))
          """)
        return dirty
      }
      if repaired { store.changed() }
    }
    try Task.checkCancellation()
    detail = "Looking for changes in Photos…"
    let summary = try await scanner.ingest(database: database, automatic: automatic) {
      [weak self] done, total in
      await self?.setProgress("Scanning photos", done, total)
    }
    try Task.checkCancellation()
    if !automatic || summary.needsGrouping {
      detail = "Grouping photos by time and location…"
      fraction = nil
      if automatic { PalateReporting.event("scan_started") }
      createdVisits = try await PhotoVisitGrouper.run(database: database)
      if summary.inserted > 0 || createdVisits > 0 { store.changed() }
      try Task.checkCancellation()
      detail = "Matching calendar events…"
      try await PalateCalendar.shared.enrich(store: store, requestPermission: !automatic)
      if !automatic { try await runVision(store: store, scope: .quick) }
      try await database.write { db in
        try db.execute(
          "DELETE FROM app_metadata WHERE key='automatic_photo_quick_pipeline_incomplete'")
      }
    }
    if automatic {
      try Task.checkCancellation()
      try await runVision(store: store, scope: .automatic)
    } else {
      if PhotoAssetVisitFoodDetectionStrategy.resolve() == .fullPlanV1 {
        let remaining = try await PhotoFoodAnalyzer.pendingCount(database)
        if remaining > 0 && (initial ? (libraryCount ?? Int.max) < 10_000 : remaining < 10_000) {
          try await runVision(store: store, scope: .all)
        }
      }
      try await database.write { db in try db.execute("PRAGMA main.optimize") }
      if message == nil { message = "Done!" }
    }
    if !automatic || summary.needsGrouping {
      PalateReporting.event(
        "scan_completed", fields: ["photo_count": summary.inserted, "visit_count": createdVisits])
    }
  }

  private func runVision(store: PalateStore, scope: PhotoFoodAnalyzer.Scope) async throws {
    detail = "Checking photos for food…"
    fraction = nil
    // No-change foreground checks should leave the journal's cached projections intact.
    if case .automatic = scope,
      try await PhotoFoodAnalyzer.pendingCount(store.database, scope: scope) == 0
    {
      return
    }
    defer { store.changed() }
    let result = try await analyzer.analyze(database: store.database, scope: scope) {
      [weak self] done, total in
      await self?.setProgress("Checking photos for food", done, total)
    }
    if scope != .quick && activity != .automatic {
      func photos(_ count: Int) -> String {
        "\(count.formatted()) photo\(count == 1 ? "" : "s")"
      }
      if result.analyzed == 0 {
        if result.failed > 0 && activity == .vision {
          throw StorageError("Could not analyze \(photos(result.failed)).")
        }
        message =
          result.failed > 0
          ? "Could not analyze \(photos(result.failed))." : "No photos available to deep scan."
      } else {
        let noun = result.analyzed == 1 ? "photo" : "photos"
        message =
          "Found \(result.food.formatted()) food photo\(result.food == 1 ? "" : "s") in \(result.analyzed.formatted()) analyzed \(noun)"
          + (result.failed > 0 ? ". \(photos(result.failed)) could not be analyzed." : ".")
      }
    }
  }

  private func setProgress(_ phase: String, _ done: Int, _ total: Int) {
    detail = "\(phase) · \(done.formatted()) of \(total.formatted())"
    fraction = total > 0 ? Double(done) / Double(total) : nil
    if timedPhase != phase {
      timedPhase = phase
      phaseStart = Date()
      phaseBaseline = done
      pace = nil
      return
    }
    let elapsed = Date().timeIntervalSince(phaseStart)
    guard elapsed >= 1, done > phaseBaseline, done < total else {
      pace = nil
      return
    }
    let rate = Double(done - phaseBaseline) / elapsed
    let remaining = Duration.seconds(Double(total - done) / rate)
    pace =
      "\(Int(rate.rounded()).formatted()) photos/sec · \(remaining.formatted(.time(pattern: .minuteSecond))) remaining"
  }
}
