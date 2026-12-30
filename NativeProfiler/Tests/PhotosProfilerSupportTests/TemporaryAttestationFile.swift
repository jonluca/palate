import Foundation

@testable import BatchAssetInfoCore

struct TemporaryAttestationFile {
  typealias Attestation = PhotoAssetVisionResultTransportRuntimeAttestation
  let directoryURL: URL
  let fileURL: URL

  init() throws {
    directoryURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    fileURL = directoryURL.appendingPathComponent("attestation.json")
    try FileManager.default.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: false
    )
  }

  func scanEnvironment(
    runID: String,
    configuredStrategy: String? = nil
  ) -> [String: String] {
    var environment = [
      PhotoAssetScanRuntimeAttestation.validationRunIDEnvironmentKey: runID,
      PhotoAssetScanRuntimeAttestation.validationAttestationPathEnvironmentKey: fileURL.path,
    ]
    if let configuredStrategy {
      environment[PhotoAssetScanStrategy.environmentKey] = configuredStrategy
    }
    return environment
  }

  func visionEnvironment(
    runID: String,
    configuredTransport: String? = nil,
    fileURL: URL? = nil
  ) -> [String: String] {
    var environment = [
      Attestation.validationRunIDEnvironmentKey: runID,
      Attestation.validationAttestationPathEnvironmentKey: (fileURL ?? self.fileURL).path,
    ]
    if let configuredTransport {
      environment[PhotoAssetClassificationRuntimeConfiguration.resultTransportEnvironmentKey] =
        configuredTransport
    }
    return environment
  }

  func payload(fileURL: URL? = nil) throws -> Attestation.Payload {
    try JSONDecoder().decode(
      Attestation.Payload.self,
      from: Data(contentsOf: fileURL ?? self.fileURL)
    )
  }

  func remove() {
    try? FileManager.default.removeItem(at: directoryURL)
  }
}
