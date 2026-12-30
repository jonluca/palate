import CalendarBatchMutationProfilerSupport
import Foundation
import ProfilerCore

@main
struct PalateCalendarBatchMutationProfilerMain {
  static func main() {
    do {
      let arguments = try CalendarBatchMutationProfilerArguments(
        commandLineArguments: Array(CommandLine.arguments.dropFirst())
      )
      if arguments.showHelp {
        print(CalendarBatchMutationProfilerArguments.usage)
        return
      }

      let report = try CalendarBatchMutationProfilerRunner().run(arguments: arguments)
      print(try CalendarBatchMutationProfilerJSONEncoder.string(for: report))
    } catch {
      let failure = CalendarBatchMutationProfilerFailureReport(
        errorType: String(reflecting: type(of: error)),
        message: error.localizedDescription
      )
      ReportJSON.fail(failure)
    }
  }
}
