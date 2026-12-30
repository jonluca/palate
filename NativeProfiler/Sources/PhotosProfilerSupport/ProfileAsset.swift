import Foundation

struct ProfileAsset: Equatable, Sendable {
  enum MediaType: Sendable { case image, video }

  let identifier: String
  let mediaType: MediaType

  static func summarize(_ assets: ArraySlice<Self>) -> (digest: String, images: Int, videos: Int) {
    var digest = StableIdentifierDigest()
    var images = 0
    for asset in assets {
      digest.add(asset.identifier)
      if asset.mediaType == .image { images += 1 }
    }
    return (digest.signature, images, assets.count - images)
  }

  /// Check decoded keys and values so JSON escaping cannot hide a local identifier.
  static func identifiersAbsent(from report: some Encodable, assets: some Sequence<Self>) throws -> Bool {
    var strings = Set<String>()
    func collect(_ value: Any) {
      if let string = value as? String {
        strings.insert(string)
      } else if let array = value as? [Any] {
        for element in array { collect(element) }
      } else if let dictionary = value as? [String: Any] {
        for (key, element) in dictionary {
          strings.insert(key)
          collect(element)
        }
      }
    }
    try collect(JSONSerialization.jsonObject(with: JSONEncoder().encode(report), options: .fragmentsAllowed))
    let ids = assets.map(\.identifier)
    let shortest = ids.lazy.map(\.count).min() ?? 0
    return strings.allSatisfy { value in
      value.count < shortest || ids.allSatisfy { !value.contains($0) }
    }
  }
}
