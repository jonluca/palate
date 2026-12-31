import CryptoKit
import Foundation

enum GuideTests {
  static func run(_ database: PalateDatabase, directory: URL) async throws {
    try await checkBundledGuide(database, directory: directory)
    let active = try await database.catalogVersion()
    let version = "catalog-v1-" + String(repeating: "a", count: 64)
    let folder = await database.catalogDirectory
    let incomplete = folder.appendingPathComponent(version + ".sqlite")
    try SQLiteConnection(url: incomplete).script(
      """
      PRAGMA user_version=1;
      CREATE TABLE catalog_metadata(key,value);
      INSERT INTO catalog_metadata VALUES('schema_version','1');
      CREATE TABLE restaurants AS SELECT 1 AS id;
      CREATE TABLE restaurant_awards AS SELECT 1 AS restaurant_id;
      CREATE TABLE current_listings AS SELECT 1 AS restaurant_id;
      """)
    do {
      try await database.installCatalog(
        url: incomplete, receipt: .init(version: version, publishedAt: nil, byteLength: nil, etag: nil))
      preconditionFailure("An incomplete release replaced the usable guide")
    } catch GuideDelta.Failure.invalidRelease {}
    let stillActive = try await database.catalogVersion()
    precondition(stillActive == active)
    try await database.write { db in
      try PalateDatabase.setMetadata(db, key: "michelin_dataset_version", value: version)
      try PalateDatabase.setMetadata(db, key: "michelin_catalog_receipt", value: "invalid")
    }
    let reopened = PalateDatabase(documentsURL: directory, resourcesURL: directory)
    let fallback = try await reopened.catalogVersion()
    let visits = try await reopened.read { try $0.hasRow("SELECT 1 FROM visits") }
    precondition(fallback == active && visits)
    try checkPatch(directory)
    print("Passed guide fallback, journal preservation and delta validation")
  }

  private static func checkBundledGuide(_ database: PalateDatabase, directory: URL) async throws {
    let release = try GuideRelease.decode(
      Data(contentsOf: directory.appendingPathComponent("michelin-catalog.json")))
    let file = try await database.catalog().url
    try GuideDelta.verified(file, size: release.artifact.byteLength, hash: release.version)
    try await database.read { db in
      let first = try GuideDescriptions.text(for: 1, db: db)
      let last = try GuideDescriptions.text(for: 1_101_570, db: db)
      precondition(first?.hasPrefix("From the get-go") == true && last?.contains("River Wyre") == true)
    }

    // A second offline launch must reuse the SQLite file, even with no archive available.
    let packed = directory.appendingPathComponent("michelin-catalog.sqlite.lzma")
    let saved = directory.appendingPathComponent("saved.lzma")
    try FileManager.default.moveItem(at: packed, to: saved)
    let cached = try await PalateDatabase(documentsURL: directory, resourcesURL: directory).catalog()
    precondition(cached.url == file && cached.receipt.version == release.datasetVersion)

    // A bad expansion must never be published. The next valid attempt should recover.
    let damaged = Data("truncated".utf8)
    try damaged.write(to: file, options: .atomic)
    try (damaged as NSData).compressed(using: .lzma).write(to: packed)
    do {
      _ = try await PalateDatabase(documentsURL: directory, resourcesURL: directory).catalog()
      preconditionFailure("An invalid seed replaced the cached file")
    } catch GuideDelta.Failure.invalidRelease {}
    let unchanged = try Data(contentsOf: file)
    precondition(unchanged == damaged)
    try FileManager.default.removeItem(at: packed)
    try FileManager.default.moveItem(at: saved, to: packed)
    let recovered = try await PalateDatabase(documentsURL: directory, resourcesURL: directory).catalog()
    try GuideDelta.verified(recovered.url, size: release.artifact.byteLength, hash: release.version)
    print("Passed offline guide expansion, reuse, corruption recovery and historical descriptions")
  }

  private static func checkPatch(_ directory: URL) throws {
    let source = directory.appendingPathComponent("source")
    let patch = directory.appendingPathComponent("patch")
    let output = directory.appendingPathComponent("patched")
    let original = Data("ABC".utf8), target = Data("BCD".utf8)
    try original.write(to: source)
    let from = SHA256.hash(data: original), to = SHA256.hash(data: target)
    let header = Data("MGCATD01".utf8) + Data(from) + Data(to) + Data([3, 0, 0, 0])
    func apply(_ instructions: [UInt8]) throws {
      let delta = header + Data(instructions)
      try delta.write(to: patch)
      let step = GuideDelta.Step(
        fromVersion: GuideDelta.hex(from), toVersion: GuideDelta.hex(to), format: "palate-delta-v1",
        sha256: GuideDelta.hex(SHA256.hash(data: delta)), url: "", byteLength: delta.count,
        targetByteLength: target.count)
      try GuideDelta.apply(step, source: source, patch: patch, destination: output)
    }
    let valid: [UInt8] = [1, 1, 0, 0, 0, 2, 0, 0, 0, 2, 1, 0, 0, 0, 68]
    for invalid in [Array(valid.dropLast()), [1, 3, 0, 0, 0, 3, 0, 0, 0], [2, 3, 0, 0, 0, 1, 2, 3]] {
      do {
        try apply(invalid)
        preconditionFailure("Bad patch succeeded")
      } catch GuideDelta.Failure.invalidRelease {}
      precondition(!FileManager.default.fileExists(atPath: output.path))
    }
    try apply(valid)
    let data = try Data(contentsOf: output)
    precondition(data == target)
  }
}
