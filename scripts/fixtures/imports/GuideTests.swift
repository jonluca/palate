import CryptoKit
import Foundation

enum GuideTests {
  static func run(_ database: PalateDatabase, directory: URL) async throws {
    let active = try await database.catalogVersion()
    let version = "catalog-v1-" + String(repeating: "a", count: 64)
    let folder = await database.catalogDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
