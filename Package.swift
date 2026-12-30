// swift-tools-version: 6.0

import PackageDescription

private let calendar = "modules/calendar-matching/ios"

private let adapter = Target.target(
  name: "CalendarEventKitMutationAdapter",
  dependencies: ["CalendarBatchMutationCore"],
  path: calendar,
  exclude: ["Core", "MutationCore"],
  sources: ["CalendarEventKitMutationBackend.swift", "CalendarEventKitMutationError.swift"],
  linkerSettings: [.linkedFramework("EventKit")]
)

private func support(
  _ name: String, dependencies: [Target.Dependency] = [], frameworks: [String] = []
) -> Target {
  .target(
    name: name, dependencies: dependencies, path: "NativeProfiler/Sources/\(name)",
    linkerSettings: frameworks.map { .linkedFramework($0) })
}

private func profiler(
  _ name: String, using dependency: Target.Dependency, frameworks: [String] = []
) -> Target {
  .executableTarget(
    name: name, dependencies: [dependency, "ProfilerCore"], path: "NativeProfiler/Sources/\(name)",
    linkerSettings: frameworks.map { .linkedFramework($0) })
}

private func tests(_ name: String, dependencies: [Target.Dependency] = []) -> Target {
  .testTarget(
    name: "\(name)Tests", dependencies: dependencies + [.byName(name: name)],
    path: "NativeProfiler/Tests/\(name)Tests")
}

private let libraries: [Target] = [
  .target(
    name: "BatchAssetInfoCore", path: "modules/batch-asset-info/ios/Core",
    linkerSettings: [.linkedLibrary("sqlite3")]),
  .target(name: "CalendarBatchMutationCore", path: "\(calendar)/MutationCore"),
  support("CalendarBatchMutationProfilerSupport", dependencies: ["ProfilerCore"]),
  support(
    "CalendarEventKitMutationProfilerSupport",
    dependencies: ["ProfilerCore", "ProfilerEventAccess", "CalendarBatchMutationCore", "CalendarEventKitMutationAdapter"],
    frameworks: ["CryptoKit", "EventKit"]),
  support(
    "CalendarLibraryProfilerSupport", dependencies: ["ProfilerCore", "ProfilerEventAccess", "CalendarMatchingCore"],
    frameworks: ["EventKit"]),
  .target(name: "CalendarMatchingCore", path: "\(calendar)/Core"),
  support("PhotosProfilerSupport", dependencies: ["ProfilerCore", "BatchAssetInfoCore"], frameworks: ["Photos"]),
]

private let testSupport = Target.target(
  name: "CalendarMutationTestSupport", dependencies: ["CalendarBatchMutationCore"],
  path: "NativeProfiler/Tests/CalendarMutationTestSupport")

private let executables = [
  profiler("PalateCalendarProfiler", using: "CalendarMatchingCore"),
  profiler("PalateCalendarBatchMutationProfiler", using: "CalendarBatchMutationProfilerSupport"),
  profiler(
    "PalateCalendarEventKitMutationProfiler", using: "CalendarEventKitMutationProfilerSupport",
    frameworks: ["AppKit"]),
  profiler("PalateCalendarLibraryProfiler", using: "CalendarLibraryProfilerSupport", frameworks: ["AppKit"]),
  profiler("PalatePhotosProfiler", using: "PhotosProfilerSupport", frameworks: ["AppKit", "Photos"]),
]

let package = Package(
  name: "PalateNativeProfiling",
  platforms: [.macOS(.v13), .iOS(.v16)],
  products: libraries.map { .library(name: $0.name, targets: [$0.name]) }
    + executables.map { .executable(name: $0.name, targets: [$0.name]) },
  targets: libraries + [
    adapter, support("ProfilerCore", frameworks: ["CryptoKit"]),
    support("ProfilerEventAccess", frameworks: ["EventKit"]),
  ] + executables + [
    testSupport,
    tests("PhotosProfilerSupport", dependencies: ["BatchAssetInfoCore"]),
    tests("CalendarMatchingCore"),
    tests("CalendarBatchMutationCore", dependencies: ["CalendarMutationTestSupport"]),
    tests("CalendarBatchMutationProfilerSupport"),
    tests("CalendarEventKitMutationProfilerSupport", dependencies: ["CalendarBatchMutationCore", "CalendarMutationTestSupport"]),
    tests("CalendarLibraryProfilerSupport"),
  ]
)
