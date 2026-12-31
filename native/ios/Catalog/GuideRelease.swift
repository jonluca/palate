import Foundation

/// The bundled guide and network updates use the same release manifest and journal receipt.
struct GuideRelease: Decodable, Sendable {
  struct Artifact: Decodable {
    let byteLength: Int
    let sha256, url: String
  }

  struct Installation {
    let url: URL
    let receipt: Receipt
  }

  struct Receipt: Codable {
    let version: String
    let publishedAt: String?
    let byteLength: Int?
    let etag: String?

    var publication: Date? { publishedAt.flatMap(GuideRelease.date) }
  }

  let schemaVersion: Int
  let version, publishedAt: String
  let artifact: Artifact
  static let prefix = "catalog-v1-"
  var datasetVersion: String { Self.prefix + version }

  private static func date(_ stamp: String) -> Date? {
    (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
      ?? (try? Date(stamp, strategy: .iso8601))
  }

  static func decode(_ data: Data) throws -> Self {
    let release = try JSONDecoder().decode(Self.self, from: data)
    guard release.schemaVersion == 1, isHash(release.version),
      release.artifact.sha256 == release.version, date(release.publishedAt) != nil,
      release.artifact.url == "/v1/catalog/releases/\(release.version).sqlite",
      (1...Int(UInt32.max)).contains(release.artifact.byteLength)
    else { throw GuideDelta.Failure.invalidRelease }
    return release
  }

  static func isHash(_ value: some StringProtocol) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  static func isDataset(_ value: String) -> Bool {
    value.hasPrefix(prefix) && isHash(value.dropFirst(prefix.count))
  }

  func receipt(etag: String? = nil) -> Receipt {
    Receipt(version: datasetVersion, publishedAt: publishedAt, byteLength: artifact.byteLength, etag: etag)
  }
}
