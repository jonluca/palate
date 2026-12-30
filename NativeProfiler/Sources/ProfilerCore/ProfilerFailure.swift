import Foundation

public struct ProfilerFailure: Codable, Sendable {
  public let schemaVersion: Int
  public let status: String
  public let errorType: String
  public let message: String
  public let authorizationStatus: String?

  public init(errorType: String, message: String, authorizationStatus: String? = nil) {
    schemaVersion = 1
    status = "error"
    self.errorType = errorType
    self.message = message
    self.authorizationStatus = authorizationStatus
  }

  package init(_ error: any Error, authorizationStatus: String? = nil) {
    self.init(errorType: String(reflecting: type(of: error)), message: error.localizedDescription,
      authorizationStatus: authorizationStatus)
  }
}
