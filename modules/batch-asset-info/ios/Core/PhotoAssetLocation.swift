import CoreLocation

public struct PhotoAssetLocation: Sendable {
  public let latitude: Double
  public let longitude: Double

  public init?(latitude: Double, longitude: Double) {
    guard CLLocationCoordinate2DIsValid(.init(latitude: latitude, longitude: longitude)) else { return nil }
    self.latitude = latitude
    self.longitude = longitude
  }
}
