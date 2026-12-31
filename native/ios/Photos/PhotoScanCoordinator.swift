import BatchAssetInfoCore
import Foundation
import Observation
import Photos
import os

@MainActor @Observable
final class PhotoScanCoordinator {
  enum Scan: Equatable {
    case initial, rescan, automatic, deep(completesScan: Bool), visit(String)

    var title: String {
      switch self {
      case .automatic: "Updating photos…"
      case .deep, .visit: "Deep scanning…"
      case .initial, .rescan: "Scanning…"
      }
    }
  }

  enum Notice {
    case message(String), failure(String)

    var text: String {
      switch self { case .message(let text), .failure(let text): text }
    }
  }

  struct Progress {
    var detail: String
    var fraction: Double?
    var pace: String?
    fileprivate var baseline: (time: ContinuousClock.Instant, count: Int)?
  }

  private enum Refresh { case ready, pending, paused, interrupted }
  private var refresh = Refresh.ready
  private enum Work { case editing, scanning(Task<Void, Never>) }
  private var work: Work?
  private var task: Task<Void, Never>? {
    guard case .scanning(let task) = work else { return nil }
    return task
  }
  private(set) var lastScan: Scan?
  private(set) var progress = Progress(detail: "")
  private(set) var notice: Notice?
  private(set) var finishedScan = false
  private(set) var libraryCount: Int?
  private(set) var pendingCount: Int?
  private(set) var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite) {
    didSet {
      guard authorization != oldValue else { return }
      libraryCount = nil
      PhotoAssetThumbnailStore.shared.clearCaches()
    }
  }
  var activity: Scan? { task == nil ? nil : lastScan }
  var isWorking: Bool { work != nil }
  var refreshInterrupted: Bool { refresh == .interrupted }
  var hasAccess: Bool { authorization == .authorized || authorization == .limited }

  @ObservationIgnored private var observer: PhotoLibraryObserver?
  @ObservationIgnored private weak var activeStore: PalateStore?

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
    do { pendingCount = try await PhotoFoodAnalyzer.pendingCount(store.database) }
    catch { notice = .failure(error.localizedDescription) }
  }

  func prepareScreen() {
    guard !isWorking else { return }
    finishedScan = false
    notice = nil
  }

  func requestAccess(store: PalateStore) async {
    authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    await updateCounts(store: store)
  }

  func refreshIfAuthorized(store: PalateStore) {
    authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard hasAccess else { return suspendAutomaticRefresh() }
    activeStore = store
    if observer == nil {
      let changes = PhotoLibraryObserver { [weak self] in
        Task { @MainActor in self?.scheduleRefresh() }
      }
      observer = changes
      PHPhotoLibrary.shared().register(changes)
    }
    retryRefresh()
  }

  func suspendAutomaticRefresh() {
    activeStore = nil
    if refresh == .pending { refresh = .ready }
    if activity == .automatic { task?.cancel() }
    if let observer {
      PHPhotoLibrary.shared().unregisterChangeObserver(observer)
      self.observer = nil
    }
  }

  func cancel() {
    if activity == .automatic { refresh = .paused }
    task?.cancel()
  }

  func retryRefresh() {
    refresh = .ready
    scheduleRefresh()
  }

  func dismissRefreshError() { refresh = .paused }

  private func scheduleRefresh() {
    guard let activeStore, refresh == .ready || refresh == .pending else { return }
    refresh = isWorking ? .pending : .ready
    if !isWorking { start(.automatic, store: activeStore) }
  }

  private func finish() {
    work = nil
    if refresh == .pending { scheduleRefresh() }
  }

  func withKeywordChanges(_ operation: @MainActor () async throws -> Void) async throws {
    guard !isWorking else { throw PhotoScanError.busy }
    work = .editing
    defer { finish() }
    try await operation()
  }

  func resetJournal(store: PalateStore) async throws {
    guard !isWorking, store.dataOperations == 0 else {
      throw StorageError("Finish the current scan or data operation before resetting.")
    }
    let resumeOnFailure = activeStore != nil
    suspendAutomaticRefresh()
    work = .editing
    defer { finish() }
    do { try await PalateCalendar.shared.resetJournal(store: store) }
    catch {
      if resumeOnFailure { refreshIfAuthorized(store: store) }
      throw error
    }
    suspendAutomaticRefresh()
    refresh = .ready
    lastScan = nil
    progress = Progress(detail: "")
    notice = nil
    finishedScan = false
    libraryCount = nil
    pendingCount = nil
  }

  func start(_ scan: Scan, store: PalateStore) {
    guard !isWorking else { return }
    lastScan = scan
    notice = nil
    if scan != .automatic { finishedScan = false }
    if refreshInterrupted { refresh = .paused }
    if scan == .initial || scan == .rescan { refresh = .ready }
    progress = Progress(detail: scan == .automatic ? "Checking saved photos…" : "Opening Photos…")
    work = .scanning(Task {
      defer { finish() }
      do {
        if scan != .automatic {
          authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
          guard hasAccess else { throw PhotoScanError.permission }
        }
        try Task.checkCancellation()
        switch scan {
        case .visit(let id):
          try await runVision(store, .visit(id))
        case .deep(let completesScan):
          try await runVision(store, .all)
          finishedScan = completesScan
        case .initial, .rescan, .automatic:
          try await runScan(store, scan)
        }
        if !Task.isCancelled { pendingCount = try? await PhotoFoodAnalyzer.pendingCount(store.database) }
      } catch is CancellationError {
        notice = .message("Scan paused. Saved progress is ready to resume.")
      } catch {
        notice = .failure(error.localizedDescription)
        if scan == .automatic, case PhotoScanError.libraryUnresponsive = error { refresh = .interrupted }
      }
    })
  }

  private func runScan(_ store: PalateStore, _ scan: Scan) async throws {
    let state = store.signposter.beginInterval("Photo scan", id: store.signposter.makeSignpostID())
    defer { store.signposter.endInterval("Photo scan", state) }
    let database = store.database
    let automatic = scan == .automatic
    if automatic {
      if try await PhotoFoodAnalyzer.repairQueue(database) { store.changed() }
    } else {
      if libraryCount == nil { await updateCounts(store: store) }
      PalateReporting.event(.scanStarted)
    }

    progress = Progress(detail: "Looking for changes in Photos…")
    let summary = try await PhotoMetadataScanner().ingest(database: database, automatic: automatic) {
      done, total in await self.setProgress("Scanning photos", done, total)
    }
    try Task.checkCancellation()
    if automatic && !summary.needsGrouping { return try await runVision(store, .automatic) }

    if automatic { PalateReporting.event(.scanStarted) }
    progress = Progress(detail: "Grouping photos by time and location…")
    let created = try await PhotoVisitGrouper.run(database: database)
    if summary.inserted > 0 || created > 0 { store.changed() }
    try Task.checkCancellation()
    progress = Progress(detail: "Preparing calendar matching…")
    try await PalateCalendar.shared.enrich(store: store, requestPermission: !automatic) { update in
      self.setCalendarProgress(update)
    }
    try Task.checkCancellation()
    if !automatic { try await runVision(store, .quick) }
    try await database.write { db in
      try db.execute("DELETE FROM app_metadata WHERE key='automatic_photo_quick_pipeline_incomplete'")
    }

    if automatic {
      try Task.checkCancellation()
      try await runVision(store, .automatic)
    } else {
      if PhotoAssetVisitFoodDetectionStrategy.resolve() == .fullPlanV1 {
        let remaining = try await PhotoFoodAnalyzer.pendingCount(database)
        let size = scan == .initial ? libraryCount ?? Int.max : remaining
        if remaining > 0, size < 10_000 { try await runVision(store, .all) }
      }
      try await database.write { try $0.execute("PRAGMA main.optimize") }
      notice = notice ?? .message("Done!")
      finishedScan = true
    }
    PalateReporting.event(.scanCompleted(photos: summary.inserted, visits: created))
  }

  private func runVision(_ store: PalateStore, _ scope: PhotoFoodAnalyzer.Scope) async throws {
    progress = Progress(detail: "Checking photos for food…")
    // No-change foreground checks should leave the journal's cached projections intact.
    if scope == .automatic, try await PhotoFoodAnalyzer.pendingCount(store.database, scope: scope) == 0 {
      return
    }
    defer { store.changed() }
    let result = try await PhotoFoodAnalyzer().analyze(database: store.database, scope: scope) {
      done, total in await self.setProgress("Checking photos for food", done, total)
    }
    guard scope != .quick && scope != .automatic else { return }
    if result.analyzed == 0, result.failed > 0, activity != .initial, activity != .rescan {
      throw StorageError(result.summary)
    }
    notice = .message(result.summary)
  }

  private func setCalendarProgress(_ update: CalendarEnrichmentPlan.Progress) {
    let detail = switch update.stage {
    case .reading(let done, let total):
      "Reading calendars · \(done.formatted()) of \(total.formatted()) date ranges"
    case .matching(let done, let total):
      "Matching calendar events · \(done.formatted()) of \(total.formatted()) visits"
    case .saving: "Saving calendar matches…"
    case .finished: "Calendar matching complete"
    }
    progress = Progress(detail: detail, fraction: update.fraction)
  }

  private func setProgress(_ phase: String, _ done: Int, _ total: Int) {
    let baseline = progress.baseline ?? (time: .now, count: done)
    let detail = "\(phase) · \(done.formatted()) of \(total.formatted())"
    progress = Progress(detail: detail, fraction: total > 0 ? Double(done) / Double(total) : nil, baseline: baseline)
    let elapsed = baseline.time.duration(to: .now)
    guard elapsed >= .seconds(1), done > baseline.count, done < total else { return }
    let rate = Double(done - baseline.count) / (elapsed / .seconds(1))
    let remaining = Duration.seconds(Double(total - done) / rate)
    progress.pace =
      "\(Int(rate.rounded()).formatted()) photos/sec · \(remaining.formatted(.time(pattern: .minuteSecond))) remaining"
  }
}
