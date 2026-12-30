import Foundation
import Testing

@testable import CalendarMatchingCore

@Suite("Calendar matching runtime attestation")
struct CalendarMatchingRuntimeAttestationTests {
  private typealias Attestation = CalendarMatchingRuntimeAttestation
  private typealias Configuration = CalendarMatchingRuntimeConfiguration

  private struct Payload: Decodable {
    let schemaVersion: Int
    let runId: String
    let resolvedStrategy: String
    let resolvedGapDays: Double
  }

  private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  private func write(_ environment: [String: String]) -> Bool {
    Attestation.writeIfRequested(
      configuration: .resolve(environment: environment), environment: environment)
  }

  @Test("An atomic replacement records the resolved configuration")
  func writesResolvedConfiguration() throws {
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("stale".utf8).write(to: file)
    for (strategy, gap, expected, days) in [("sparse", "14.5", "sparse", 14.5), ("invalid", "999", "broad", 7)] {
      let environment = [
        Configuration.queryStrategyEnvironmentKey: strategy,
        Configuration.queryGapDaysEnvironmentKey: gap,
        Attestation.validationRunIDEnvironmentKey: "run-\(strategy)",
        Attestation.validationAttestationPathEnvironmentKey: file.path,
      ]
      try #require(write(environment))
      let payload = try JSONDecoder().decode(Payload.self, from: Data(contentsOf: file))
      #expect(payload.schemaVersion == 1)
      #expect(payload.runId == "run-\(strategy)")
      #expect(payload.resolvedStrategy == expected)
      #expect(payload.resolvedGapDays == days)
    }
  }

  @Test("Both validation environment values must be nonempty")
  func requiresRunIDAndPath() {
    defer { try? FileManager.default.removeItem(at: file) }
    let id = Attestation.validationRunIDEnvironmentKey
    let path = Attestation.validationAttestationPathEnvironmentKey
    #expect(!write([path: file.path]))
    #expect(!write([id: "", path: file.path]))
    #expect(!write([id: "run", path: ""]))
    #expect(!write([id: "run"]))
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test("An unwritable destination is ignored")
  func ignoresWriteFailure() {
    let path = file.appendingPathComponent("attestation.json").path
    #expect(!write([
      Attestation.validationRunIDEnvironmentKey: "failed-run",
      Attestation.validationAttestationPathEnvironmentKey: path,
    ]))
    #expect(!FileManager.default.fileExists(atPath: path))
  }
}
