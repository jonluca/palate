import BatchAssetInfoCore
import Foundation
import Observation
import Photos
import os

@MainActor @Observable
final class PhotoScanCoordinator {
  enum Scan: Equatable {
    case library, automatic, visit(String)

    var title: String {
      switch self {
      case .automatic: "Updating photos…"
      case .library, .visit: "Scanning…"
      }
    }
  }

  enum Notice {
    case message(String), failure(String)
  }

  struct Progress {
    var detail: String
    var fraction: Double?
    var pace: String?
    fileprivate var baseline: (time: ContinuousClock.Instant, count: Int)?
  }

  private enum Refresh { case ready, pending, paused, interrupted }
  private var refresh = Refresh.ready
  private enum Work { case editing, background, scanning(Task<Void, Never>) }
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
  let background = BackgroundPhotoRefresh(
    hasAccess: {
      let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      return access == .authorized || access == .limited
    }, schedule: BackgroundPhotoTask.schedule)

  @ObservationIgnored private var observer: PhotoLibraryObserver?
  @ObservationIgnored private weak var activeStore: PalateStore?

  func updateLibraryCount() async {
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
  }

  func prepareScreen() {
    guard !isWorking else { return }
    finishedScan = false
    notice = nil
  }

  func requestAccess() async {
    authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    await updateLibraryCount()
  }

  func refreshIfAuthorized(store: PalateStore) {
    authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    background.resumeForeground()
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

  func refreshInBackground(store: PalateStore) async throws {
    guard !isWorking, activeStore == nil, store.dataOperations == 0 else { throw PhotoScanError.busy }
    work = .background
    defer { finish() }
    try await store.prepare()
    try Task.checkCancellation()
    guard background.canRefresh(), activeStore == nil, store.dataOperations == 0 else { throw CancellationError() }
    try await runScan(store, scope: .background)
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
    background.reset()
    refresh = .ready
    lastScan = nil
    progress = Progress(detail: "")
    notice = nil
    finishedScan = false
    libraryCount = nil
  }

  func start(_ scan: Scan, store: PalateStore) {
    guard !isWorking else { return }
    lastScan = scan
    notice = nil
    if scan != .automatic { finishedScan = false }
    if refreshInterrupted { refresh = .paused }
    if scan == .library { refresh = .ready }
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
        case .library: try await runScan(store, scope: .all)
        case .automatic: try await runScan(store, scope: .automatic)
        }
      } catch is CancellationError {
        notice = .message("Scan paused. Saved progress is ready to resume.")
      } catch {
        notice = .failure(error.localizedDescription)
        if scan == .automatic, case PhotoScanError.libraryUnresponsive = error { refresh = .interrupted }
      }
    })
  }

  private func runScan(_ store: PalateStore, scope: PhotoFoodAnalyzer.Scope) async throws {
    let state = store.signposter.beginInterval("Photo scan", id: store.signposter.makeSignpostID())
    defer { store.signposter.endInterval("Photo scan", state) }
    let database = store.database
    let automatic = scope.isAutomatic
    if !automatic {
      if libraryCount == nil { await updateLibraryCount() }
      PalateReporting.event(.scanStarted)
    }

    progress = Progress(detail: "Looking for changes in Photos…")
    let summary = try await PhotoMetadataScanner().ingest(database: database) {
      done, total in await self.setProgress("Scanning photos", done, total)
    }
    try Task.checkCancellation()
    let groupVisits = !automatic || summary.needsGrouping
    var created = 0
    if groupVisits {
      if automatic { PalateReporting.event(.scanStarted) }
      progress = Progress(detail: "Grouping photos by time and location…")
      do { created = try await PhotoVisitGrouper.run(database: database) }
      catch {
        // Earlier pages can have committed before an interruption.
        store.changed()
        throw error
      }
      if summary.inserted > 0 || created > 0 { store.changed() }
      try Task.checkCancellation()
      progress = Progress(detail: "Preparing calendar matching…")
      try await PalateCalendar.shared.enrich(store: store, requestPermission: !automatic) { update in
        self.setCalendarProgress(update)
      }
      try Task.checkCancellation()
      try await database.write { db in
        try Task.checkCancellation()
        try db.execute("DELETE FROM app_metadata WHERE key=?", [.text(PhotoMetadataScanner.groupingCheckpoint)])
      }
    }

    // A saved PhotoKit checkpoint can still have unfinished analysis, even on an empty delta.
    try await runVision(store, scope)
    try Task.checkCancellation()
    if !automatic {
      try await database.write { try $0.execute("PRAGMA main.optimize") }
      try Task.checkCancellation()
      finishedScan = true
    }
    if groupVisits { PalateReporting.event(.scanCompleted(photos: summary.inserted, visits: created)) }
  }

  private func runVision(_ store: PalateStore, _ scope: PhotoFoodAnalyzer.Scope) async throws {
    progress = Progress(detail: "Checking photos for food…")
    let result: PhotoFoodAnalyzer.Result
    do {
      result = try await PhotoFoodAnalyzer().analyze(database: store.database, scope: scope) {
        done, total in await self.setProgress("Checking photos for food", done, total)
      }
    } catch {
      // Completed pages survive cancellation.
      store.changed()
      throw error
    }
    if result.changed { store.changed() }
    guard !scope.isAutomatic else { return }
    if case .visit = scope, result.analyzed == 0, result.failed > 0 {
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
