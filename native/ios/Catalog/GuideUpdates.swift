import Foundation

actor GuideUpdates {
  static let shared = GuideUpdates()
  private let origin = URL(string: "https://michelin-guide-tracker.jonlucadecaro96.workers.dev")!
  private var inFlight: Task<Void, Error>?
  private var cleaned = false
  private var lastCheck = Date.distantPast
  private var lastAttempt = Date.distantPast

  private struct Manifest: Decodable {
    struct Artifact: Decodable {
      let byteLength: Int
      let sha256, url: String
    }
    let schemaVersion: Int
    let version, publishedAt: String
    let artifact: Artifact
  }
  private struct Plan: Decodable {
    let schemaVersion: Int
    let fromVersion, toVersion, mode: String
    let patches: [GuideDelta.Step]
  }

  private func isHash(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  private func download(_ path: String) async throws -> URL {
    let (location, response) = try await URLSession.shared.download(
      from: origin.appendingPathComponent(path))
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    return location
  }

  private func patched(from: String, base: URL, target: Manifest, staging: URL) async throws -> URL
  {
    var parts = URLComponents(
      url: origin.appendingPathComponent("v1/catalog/updates"), resolvingAgainstBaseURL: false)!
    parts.queryItems = [.init(name: "from", value: from), .init(name: "to", value: target.version)]
    let (data, response) = try await URLSession.shared.data(from: parts.url!)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    let plan = try JSONDecoder().decode(Plan.self, from: data)
    guard plan.schemaVersion == 1, plan.mode == "delta", plan.fromVersion == from,
      plan.toVersion == target.version, (1...4).contains(plan.patches.count),
      plan.patches.last?.targetByteLength == target.artifact.byteLength
    else { throw GuideDelta.Failure.invalidRelease }
    var input = base
    var hash = from
    var seen: Set<String> = [from]
    var budget = target.artifact.byteLength
    for step in plan.patches {
      guard step.format == "palate-delta-v1", step.fromVersion == hash, isHash(step.toVersion),
        isHash(step.sha256),
        seen.insert(step.toVersion).inserted, step.byteLength > 76, step.byteLength < budget,
        (1...Int(UInt32.max)).contains(step.targetByteLength),
        step.url == "/v1/catalog/patches/\(hash)/\(step.toVersion)/\(step.sha256).bin"
      else { throw GuideDelta.Failure.invalidRelease }
      budget -= step.byteLength
      let file = try await download(step.url)
      defer { try? FileManager.default.removeItem(at: file) }
      let output = staging.appendingPathComponent(step.toVersion)
      try GuideDelta.apply(step, source: input, patch: file, destination: output)
      input = output
      hash = step.toVersion
    }
    guard hash == target.version else { throw GuideDelta.Failure.invalidRelease }
    return input
  }

  func refresh(_ store: PalateStore, force: Bool = false) async throws {
    if let inFlight { return try await inFlight.value }
    guard
      force
        || (Date.now.timeIntervalSince(lastCheck) > 900
          && Date.now.timeIntervalSince(lastAttempt) > 60)
    else { return }
    lastAttempt = .now
    let task = Task(priority: .utility) { try await self.update(store) }
    inFlight = task
    defer { inFlight = nil }
    try await task.value
  }

  private func cleanDirectory(_ dir: URL, keeping version: String) throws {
    let fm = FileManager.default
    guard fm.fileExists(atPath: dir.path) else { return }
    for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
      let name = file.lastPathComponent
      let otherEdition =
        name.hasPrefix("catalog-v1-") && file.pathExtension == "sqlite"
        && isHash(
          String(file.deletingPathExtension().lastPathComponent.dropFirst("catalog-v1-".count)))
        && name != version + ".sqlite"
      if otherEdition || UUID(uuidString: name) != nil { try? fm.removeItem(at: file) }
    }
  }

  private func excludeGuideFromBackup(_ directory: URL) {
    var url = directory
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try? url.setResourceValues(attributes)
  }

  private func update(_ store: PalateStore) async throws {
    let active = try await store.database.catalogVersion()
    let directory = URL.documentsDirectory.appending(
      path: "michelin-catalog", directoryHint: .isDirectory)
    if !cleaned {
      excludeGuideFromBackup(directory)
      try cleanDirectory(directory, keeping: active)
      cleaned = true
    }
    let oldHash = String(active.dropFirst("catalog-v1-".count))
    let defaults = UserDefaults.standard
    var request = URLRequest(
      url: origin.appendingPathComponent("v1/catalog/manifest"),
      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    if defaults.string(forKey: "guideCheckedVersion") == active,
      let tag = defaults.string(forKey: "guideETag")
    {
      request.setValue(tag, forHTTPHeaderField: "If-None-Match")
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 304, request.value(forHTTPHeaderField: "If-None-Match") != nil {
      lastCheck = .now
      return
    }
    guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
    let next = try JSONDecoder().decode(Manifest.self, from: data)
    guard next.schemaVersion == 1, isHash(next.version), next.artifact.sha256 == next.version,
      next.artifact.url == "/v1/catalog/releases/\(next.version).sqlite",
      (1...Int(UInt32.max)).contains(next.artifact.byteLength)
    else { throw GuideDelta.Failure.invalidRelease }
    let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    guard let published = try? Date(next.publishedAt, strategy: format) else {
      throw GuideDelta.Failure.invalidRelease
    }
    let priorDate = try await store.database.read { db in
      try db.rows(
        "SELECT json_extract(value,'$.publishedAt') AS day FROM app_metadata WHERE key='michelin_catalog_receipt'"
      ).first?.string("day")
    }
    if let priorDate, let prior = try? Date(priorDate, strategy: format), published < prior {
      lastCheck = .now
      return
    }
    let version = "catalog-v1-" + next.version
    if version != active {
      let fm = FileManager.default
      let dir = directory
      let staging = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: staging, withIntermediateDirectories: true)
      excludeGuideFromBackup(dir)
      defer { try? fm.removeItem(at: staging) }
      let file: URL
      do {
        let base = try await store.database.catalogURL()
        file = try await patched(from: oldHash, base: base, target: next, staging: staging)
      } catch {
        try Task.checkCancellation()
        let full = try await download(next.artifact.url)
        defer { try? fm.removeItem(at: full) }
        try GuideDelta.verified(full, size: next.artifact.byteLength, hash: next.version)
        file = staging.appendingPathComponent("snapshot.sqlite")
        try fm.moveItem(at: full, to: file)
      }
      let destination = dir.appendingPathComponent(version + ".sqlite")
      if fm.fileExists(atPath: destination.path) {
        _ = try fm.replaceItemAt(destination, withItemAt: file)
      } else {
        try fm.moveItem(at: file, to: destination)
      }
      let receipt: [String: Any] = [
        "version": version, "publishedAt": next.publishedAt, "byteLength": next.artifact.byteLength,
        "etag": http.value(forHTTPHeaderField: "ETag") as Any? ?? NSNull(),
      ]
      let encoded = String(
        decoding: try JSONSerialization.data(withJSONObject: receipt), as: UTF8.self)
      let catalog = try SQLiteConnection(url: destination, readOnly: true)
      guard try catalog.rows("PRAGMA quick_check").first?.string("quick_check") == "ok" else {
        throw GuideDelta.Failure.invalidRelease
      }
      try await store.database.installCatalog(url: destination, version: version, receipt: encoded)
      await store.changed()
      try cleanDirectory(directory, keeping: version)
    }
    defaults.set(http.value(forHTTPHeaderField: "ETag"), forKey: "guideETag")
    defaults.set(version, forKey: "guideCheckedVersion")
    lastCheck = .now
  }
}
