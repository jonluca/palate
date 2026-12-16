import Foundation

enum PhotoScanError: LocalizedError {
  case libraryUnresponsive, busy, permission, invalidCheckpoint, databaseReplaced, missingAssets,
    albumUnavailable
  var errorDescription: String? {
    switch self {
    case .libraryUnresponsive:
      "Photos stopped responding. Your saved progress is safe. Try scanning again."
    case .busy: "Finish the current photo scan before updating food keywords."
    case .permission: "Palate needs access to your photo library. You can allow access in Settings."
    case .invalidCheckpoint: "The saved photo-library checkpoint could not be read."
    case .databaseReplaced: "The journal changed during the scan. Start a new scan to continue."
    case .missingAssets: "Some selected photos are no longer accessible in your photo library."
    case .albumUnavailable: "Photos could not open this album for editing."
    }
  }
}
