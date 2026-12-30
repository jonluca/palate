#!/usr/bin/env swift
import CryptoKit
import Darwin
import Foundation
import SQLite3

// The checked-in seed is a directory so a release and its receipt can be swapped together.
struct Release: Decodable {
  struct Artifact: Decodable {
    let url, sha256: String
    let byteLength: Int
  }
  let schemaVersion: Int
  let version, publishedAt: String
  let artifact: Artifact

  func verifiedDate() throws -> Date {
    guard schemaVersion == 1, version.utf8.count == 64,
      version.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
      artifact.sha256 == version, (1...Int(UInt32.max)).contains(artifact.byteLength),
      artifact.url == "/v1/catalog/releases/\(version).sqlite",
      let date = (try? Date(publishedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        ?? (try? Date(publishedAt, strategy: .iso8601))
    else { throw GuideError.invalidReceipt }
    return date
  }
}

enum GuideError: Error { case invalidReceipt, invalidCatalog, badResponse, olderRelease }

func verify(_ dir: URL) throws -> Release {
  let manifest = try Data(contentsOf: dir.appendingPathComponent("michelin-catalog.json"))
  let release = try JSONDecoder().decode(Release.self, from: manifest)
  _ = try release.verifiedDate()
  let file = dir.appendingPathComponent("michelin-catalog.sqlite")
  let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
  guard bytes.count == release.artifact.byteLength,
    SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == release.version
  else { throw GuideError.invalidCatalog }
  var db: OpaquePointer?
  defer { sqlite3_close(db) }
  guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
  else { throw GuideError.invalidCatalog }
  let schema = """
    SELECT 1 FROM catalog_metadata WHERE key='schema_version' AND value='1'
      AND EXISTS(SELECT id,active,name,latitude,longitude,address,location,cuisine,
                        description,facilities_and_services,url FROM restaurants)
      AND EXISTS(SELECT id,restaurant_id,year,distinction,green_star,price FROM restaurant_awards)
      AND EXISTS(SELECT restaurant_id,distinction,green_star,price FROM current_listings)
    """
  for (sql, expected) in [("PRAGMA user_version", "1"), (schema, "1"), ("PRAGMA quick_check", "ok")] {
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
      sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0),
      String(cString: value) == expected
    else { throw GuideError.invalidCatalog }
  }
  return release
}

func refresh(_ assets: URL) async throws {
  let fm = FileManager.default
  let work = assets.appendingPathComponent(".guide-build", isDirectory: true)
  try fm.createDirectory(at: work, withIntermediateDirectories: true)
  let lock = open(work.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
  guard lock != -1 else { throw POSIXError(.EIO) }
  defer { close(lock) }
  guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(.EIO) }

  let seed = assets.appendingPathComponent("guide", isDirectory: true)
  let local = try verify(seed)
  let staging = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: staging, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: staging) }
  let origin = URL(string: "https://michelin-guide-tracker.jonlucadecaro96.workers.dev")!
  var request = URLRequest(
    url: origin.appendingPathComponent("v1/catalog/manifest"),
    cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
  request.setValue("\"\(local.version)\"", forHTTPHeaderField: "If-None-Match")
  do {
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode
    if status == 304 {
      print("Bundled guide is current.")
      return
    }
    guard status == 200 else { throw GuideError.badResponse }
    let next = try JSONDecoder().decode(Release.self, from: data)
    let date = try next.verifiedDate()
    if local.version == next.version {
      print("Bundled guide is current.")
      return
    }
    guard date >= (try local.verifiedDate()) else { throw GuideError.olderRelease }
    let (download, response2) = try await URLSession.shared.download(
      from: origin.appendingPathComponent(next.artifact.url))
    defer { try? fm.removeItem(at: download) }
    guard (response2 as? HTTPURLResponse)?.statusCode == 200 else { throw GuideError.badResponse }
    try fm.moveItem(at: download, to: staging.appendingPathComponent("michelin-catalog.sqlite"))
    try data.write(to: staging.appendingPathComponent("michelin-catalog.json"))
    _ = try verify(staging)
  } catch {
    print("Guide refresh deferred (\(error)). Keeping verified guide \(local.version).")
    return
  }
  guard renamex_np(staging.path, seed.path, UInt32(RENAME_SWAP)) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  print("Updated the verified offline guide.")
}

let script = URL(fileURLWithPath: #filePath).standardizedFileURL
let assets = script.deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("assets", isDirectory: true)
do {
  switch Array(CommandLine.arguments.dropFirst()) {
  case []: try await refresh(assets)
  case ["--verify"]:
    print("Verified guide", try verify(assets.appendingPathComponent("guide")).version)
  default:
    FileHandle.standardError.write(Data("Usage: refresh-guide.swift [--verify]\n".utf8))
    exit(2)
  }
} catch {
  FileHandle.standardError.write(Data("Guide preparation failed (\(error)).\n".utf8))
  exit(1)
}
