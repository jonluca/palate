import Foundation

public enum ReportJSON {
  public static func string<T: Encodable>(for value: T) throws -> String {
    try string(for: value, pretty: false)
  }

  package static func string<T: Encodable>(for value: T, pretty: Bool) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
    return String(decoding: try encoder.encode(value), as: UTF8.self)
  }

  package static func fail(_ failure: some Encodable, pretty: Bool = false) -> Never {
    let fallback = #"{"schemaVersion":1,"status":"error","message":"Failed to encode profiler error"}"#
    print((try? string(for: failure, pretty: pretty)) ?? fallback)
    exit(EXIT_FAILURE)
  }
}
