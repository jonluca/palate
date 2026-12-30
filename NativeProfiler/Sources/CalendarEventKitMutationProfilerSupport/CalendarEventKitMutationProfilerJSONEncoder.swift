import ProfilerCore

public enum CalendarEventKitMutationProfilerJSONEncoder {
  public static func string<T: Encodable>(for value: T) throws -> String {
    try ReportJSON.string(for: value, pretty: true)
  }
}
