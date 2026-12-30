import Testing

@testable import BatchAssetInfoCore

@Suite("Photo asset Vision visit-food validation mode")
struct PhotoAssetVisionVisitFoodValidationModeTests {
  typealias Attestation = PhotoAssetVisionResultTransportRuntimeAttestation

  @Test("Both validator environment values enable the isolated entry point")
  func enabled() {
    #expect(
      Attestation.isEnabled(environment: [
        Attestation.validationRunIDEnvironmentKey: "vision-run",
        Attestation.validationAttestationPathEnvironmentKey: "/private/tmp/vision-attestation.json",
      ])
    )
  }

  @Test(
    "Missing or malformed validator environment stays on the production entry point",
    arguments: [
      [:],
      [
        Attestation.validationRunIDEnvironmentKey: "vision-run"
      ],
      [
        Attestation.validationAttestationPathEnvironmentKey: "/private/tmp/vision-attestation.json"
      ],
      [
        Attestation.validationRunIDEnvironmentKey: "",
        Attestation.validationAttestationPathEnvironmentKey: "/private/tmp/vision-attestation.json",
      ],
      [
        Attestation.validationRunIDEnvironmentKey: "vision-run",
        Attestation.validationAttestationPathEnvironmentKey: "relative-attestation.json",
      ],
    ]
  )
  func disabled(environment: [String: String]) {
    #expect(!Attestation.isEnabled(environment: environment))
  }
}
