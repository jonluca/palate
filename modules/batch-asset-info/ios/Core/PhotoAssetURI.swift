public enum PhotoAssetURI {
  public static let schemePrefix = "ph://"

  public static func localIdentifier(from uri: String) -> String? {
    guard uri.hasPrefix(schemePrefix), uri != schemePrefix else { return nil }
    return String(uri.dropFirst(schemePrefix.count))
  }
}
