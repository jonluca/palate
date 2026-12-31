// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PalateCores",
  platforms: [.macOS(.v13), .iOS(.v17)],
  products: [.library(name: "BatchAssetInfoCore", targets: ["BatchAssetInfoCore"])],
  targets: [
    .target(name: "BatchAssetInfoCore", path: "modules/batch-asset-info/ios/Core"),
    .target(name: "CalendarMatchingCore", path: "modules/calendar-matching/ios/Core"),
    .testTarget(name: "BatchAssetInfoCoreTests", dependencies: ["BatchAssetInfoCore"]),
    .testTarget(name: "CalendarMatchingCoreTests", dependencies: ["CalendarMatchingCore"]),
  ]
)
