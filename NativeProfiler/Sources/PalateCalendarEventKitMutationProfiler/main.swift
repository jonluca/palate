import AppKit
import CalendarEventKitMutationProfilerSupport
import Foundation
import ProfilerCore

@main
struct PalateCalendarEventKitMutationProfilerMain {
  @MainActor
  static func main() async {
    do {
      let arguments = try CalendarEventKitMutationProfilerArguments(
        commandLineArguments: Array(CommandLine.arguments.dropFirst())
      )
      if arguments.showHelp {
        print(CalendarEventKitMutationProfilerArguments.usage)
        return
      }

      NSApplication.shared.setActivationPolicy(.accessory)
      let report = try await CalendarEventKitMutationProfilerRunner().run(
        arguments: arguments
      )
      print(try CalendarEventKitMutationProfilerJSONEncoder.string(for: report))
    } catch {
      var authorizationStatus: String?
      if case CalendarEventKitMutationProfilerError.calendarAccessUnavailable(let status, _) = error {
        authorizationStatus = status
      }
      ReportJSON.fail(ProfilerFailure(error, authorizationStatus: authorizationStatus), pretty: true)
    }
  }
}
