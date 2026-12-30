import CryptoKit
import Foundation
import ProfilerCore

public enum CalendarEventKitMutationProfilerStableDigest {
  public static func signature(
    for events: [CalendarEventKitMutationProfilerSemanticEvent]
  ) -> String {
    let material =
      events
      .map(\.canonicalRepresentation)
      .sorted()
      .joined(separator: "\n")
    let digest = SHA256.hash(data: Data(material.utf8))
    return ReportDigest.hex(digest)
  }
}
