/// Deterministic checksums for comparing profiler samples across runs.
public enum FNV1a {
  public static let offset: UInt64 = 14_695_981_039_346_656_037

  @inlinable
  public static func hash(_ bytes: some Sequence<UInt8>, startingAt start: UInt64 = offset) -> UInt64 {
    var result = start
    for byte in bytes { result = (result ^ UInt64(byte)) &* 1_099_511_628_211 }
    return result
  }

  public static func hex(_ value: UInt64) -> String {
    let digits = String(value, radix: 16)
    return String(repeating: "0", count: 16 - digits.count) + digits
  }
}
