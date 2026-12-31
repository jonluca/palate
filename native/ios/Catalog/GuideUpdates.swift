import Foundation

actor GuideUpdates {
  static let shared = GuideUpdates()
  private let fm = FileManager.default
  private var cleaned = false
  private enum Refresh {
    case waiting(until: Date)
    case running(Task<Void, Error>)
  }
  private var refreshState = Refresh.waiting(until: .distantPast)

  private func endpoint(_ path: String) throws -> URL {
    try URL("https://michelin-guide-tracker.jonlucadecaro96.workers.dev", strategy: .url)
      .appendingPathComponent(path)
  }

  private struct Plan: Decodable {
    let schemaVersion: Int
    let fromVersion, toVersion, mode: String
    let patches: [GuideDelta.Step]
  }

  private func download(_ path: String) async throws -> URL {
    let (location, response) = try await URLSession.shared.download(from: endpoint(path))
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      try? fm.removeItem(at: location)
      throw URLError(.badServerResponse)
    }
    return location
  }

  private func patched(from base: GuideRelease.Installation, target: GuideRelease, staging: URL)
    async throws -> URL
  {
    let from = String(base.receipt.version.dropFirst(GuideRelease.prefix.count))
    let url = try endpoint("v1/catalog/updates").appending(queryItems: [
      .init(name: "from", value: from), .init(name: "to", value: target.version),
    ])
    let (data, response) = try await URLSession.shared.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    let plan = try JSONDecoder().decode(Plan.self, from: data)
    guard plan.schemaVersion == 1, plan.mode == "delta", plan.fromVersion == from,
      plan.toVersion == target.version, (1...4).contains(plan.patches.count),
      plan.patches.last?.targetByteLength == target.artifact.byteLength
    else { throw GuideDelta.Failure.invalidRelease }
    var input = base.url
    var hash = from
    var seen: Set<String> = [from]
    var budget = target.artifact.byteLength
    for step in plan.patches {
      guard step.format == "palate-delta-v1", step.fromVersion == hash, GuideRelease.isHash(step.toVersion),
        GuideRelease.isHash(step.sha256),
        seen.insert(step.toVersion).inserted, step.byteLength > 76, step.byteLength < budget,
        (1...Int(UInt32.max)).contains(step.targetByteLength),
        step.url == "/v1/catalog/patches/\(hash)/\(step.toVersion)/\(step.sha256).bin"
      else { throw GuideDelta.Failure.invalidRelease }
      budget -= step.byteLength
      let file = try await download(step.url)
      defer { try? fm.removeItem(at: file) }
      let output = staging.appendingPathComponent(step.toVersion)
      try GuideDelta.apply(step, source: input, patch: file, destination: output)
      input = output
      hash = step.toVersion
    }
    guard hash == target.version else { throw GuideDelta.Failure.invalidRelease }
    return input
  }

  func refresh(_ store: PalateStore, force: Bool = false) async throws {
    switch refreshState {
    case .running(let task): try await task.value
    case .waiting(let until):
      guard force || Date.now > until else { return }
      var next = max(until, Date.now.addingTimeInterval(60))
      defer { refreshState = .waiting(until: next) }
      let task = Task(priority: .utility) { try await self.update(store) }
      refreshState = .running(task)
      try await task.value
      next = Date.now.addingTimeInterval(900)
    }
  }

  private func cleanDirectory(_ dir: URL, keeping version: String) throws {
    guard fm.fileExists(atPath: dir.path) else { return }
    for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
      let name = file.lastPathComponent
      let otherEdition = file.pathExtension == "sqlite" && name != version + ".sqlite"
        && GuideRelease.isDataset(file.deletingPathExtension().lastPathComponent)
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
    let active = try await store.database.catalog()
    let directory = await store.database.catalogDirectory
    if !cleaned {
      excludeGuideFromBackup(directory)
      try cleanDirectory(directory, keeping: active.receipt.version)
      cleaned = true
    }
    let defaults = UserDefaults.standard
    var request = URLRequest(
      url: try endpoint("v1/catalog/manifest"),
      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    if defaults.string(forKey: "guideCheckedVersion") == active.receipt.version {
      request.setValue(defaults.string(forKey: "guideETag"), forHTTPHeaderField: "If-None-Match")
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 304, request.value(forHTTPHeaderField: "If-None-Match") != nil { return }
    guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
    let next = try GuideRelease.decode(data)
    let receipt = next.receipt(etag: http.value(forHTTPHeaderField: "ETag"))
    if let prior = active.receipt.publication, let published = receipt.publication, published < prior {
      return
    }
    let version = next.datasetVersion
    if version != active.receipt.version {
      let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(at: staging, withIntermediateDirectories: true)
      excludeGuideFromBackup(directory)
      defer { try? fm.removeItem(at: staging) }
      let file: URL
      do {
        file = try await patched(from: active, target: next, staging: staging)
      } catch {
        try Task.checkCancellation()
        let full = try await download(next.artifact.url)
        defer { try? fm.removeItem(at: full) }
        try GuideDelta.verified(full, size: next.artifact.byteLength, hash: next.version)
        file = staging.appendingPathComponent("snapshot.sqlite")
        try fm.moveItem(at: full, to: file)
      }
      let catalog = try SQLiteConnection(url: file, readOnly: true)
      guard try catalog.first("PRAGMA quick_check")?.string("quick_check") == "ok" else {
        throw GuideDelta.Failure.invalidRelease
      }
      let destination = directory.appendingPathComponent(version + ".sqlite")
      if fm.fileExists(atPath: destination.path) {
        _ = try fm.replaceItemAt(destination, withItemAt: file)
      } else {
        try fm.moveItem(at: file, to: destination)
      }
      try await store.database.installCatalog(url: destination, receipt: receipt)
      await store.changed()
      try cleanDirectory(directory, keeping: version)
    }
    defaults.set(receipt.etag, forKey: "guideETag")
    defaults.set(version, forKey: "guideCheckedVersion")
  }
}
