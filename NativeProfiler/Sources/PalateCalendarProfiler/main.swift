import ProfilerCore

do {
  let arguments = try CalendarProfilerArguments(
    commandLineArguments: Array(CommandLine.arguments.dropFirst())
  )
  if arguments.showHelp {
    print(CalendarProfilerArguments.usage)
  } else {
    let report = try CalendarProfilerRunner().run(arguments: arguments)
    print(try ReportJSON.string(for: report))
  }
} catch {
  ReportJSON.fail(ProfilerFailure(error))
}
