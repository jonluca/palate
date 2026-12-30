import AppKit
import Foundation
import ProfilerCore
import PhotosProfilerSupport

@main
struct PalatePhotosProfilerMain {
  @MainActor
  static func main() async {
    do {
      let commandLineArguments = Array(CommandLine.arguments.dropFirst())
      if commandLineArguments.count == 1,
        let argument = commandLineArguments.first,
        argument.hasPrefix("--change-scan-database=")
      {
        let databasePath = String(argument.dropFirst("--change-scan-database=".count))
        guard !databasePath.isEmpty else {
          throw ProfilerArgumentsError.missingValue(option: "--change-scan-database")
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let report = try await PhotoLibraryChangeBenchmarkRunner().run(databasePath: databasePath)
        print(try ProfilerJSONEncoder.string(for: report))
        return
      }
      let arguments = try ProfilerArguments(commandLineArguments: commandLineArguments)
      if arguments.showHelp {
        print(ProfilerArguments.usage)
        return
      }

      NSApplication.shared.setActivationPolicy(.accessory)
      let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.jonluca.palate.photos-profiler"
      let report = try await PhotosProfilerRunner().run(
        arguments: arguments,
        bundleIdentifier: bundleIdentifier
      )
      print(try ProfilerJSONEncoder.string(for: report))
    } catch {
      var authorizationStatus: String?
      if case PhotosProfilerError.photoLibraryAccessUnavailable(let status) = error {
        authorizationStatus = status
      }
      ReportJSON.fail(ProfilerFailure(error, authorizationStatus: authorizationStatus))
    }
  }
}
