import AppKit
import CalendarLibraryProfilerSupport
import Foundation
import ProfilerCore

@main
struct PalateCalendarLibraryProfilerMain {
  @MainActor
  static func main() async {
    do {
      let arguments = try CalendarLibraryProfilerArguments(
        commandLineArguments: Array(CommandLine.arguments.dropFirst())
      )
      if arguments.showHelp {
        print(CalendarLibraryProfilerArguments.usage)
        return
      }

      NSApplication.shared.setActivationPolicy(.accessory)
      let report = try await CalendarLibraryProfilerRunner().run(
        arguments: arguments
      )
      print(try CalendarLibraryProfilerJSONEncoder.string(for: report))
    } catch {
      var authorizationStatus: String?
      if case CalendarLibraryProfilerError.calendarAccessUnavailable(let status, _) = error {
        authorizationStatus = status
      }
      ReportJSON.fail(ProfilerFailure(error, authorizationStatus: authorizationStatus))
    }
  }
}
