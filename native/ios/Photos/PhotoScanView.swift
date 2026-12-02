import PhotosUI
import SwiftUI

struct PhotoScanView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateNavigation.self) private var navigation
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  var initial = false
  var onContinue: (() -> Void)? = nil

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Image(systemName: initial ? "camera.viewfinder" : "arrow.triangle.2.circlepath")
          .font(.system(size: 38, weight: .medium)).foregroundStyle(.blue)
          .frame(width: 78, height: 78).background(.blue.opacity(0.12), in: .circle)
        Text(initial ? "Scan Your Photos" : "Rescan Photos").font(.largeTitle.bold())
        Text(
          initial
            ? "We'll scan your library for restaurant moments and organize them automatically."
            : "Scan again to find any new photos from restaurant visits."
        )
        .foregroundStyle(.secondary).multilineTextAlignment(.center)
        VStack(spacing: 16) {
          if scan.isWorking {
            ProgressView(value: scan.fraction)
            Text(scan.detail).font(.subheadline)
            if let pace = scan.pace { Text(pace).font(.caption).foregroundStyle(.secondary) }
            if scan.activity == .manual || scan.activity == .vision {
              Button("Pause", action: scan.cancel)
            }
          } else if scan.authorization == .denied || scan.authorization == .restricted {
            Label("Photo library access required", systemImage: "photo.badge.exclamationmark")
            Button("Open Settings") {
              if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }.buttonStyle(.borderedProminent)
          } else {
            if let count = scan.libraryCount {
              Label("\(count.formatted()) photos and videos", systemImage: "photo.stack")
            }
            if let message = scan.message {
              Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
            if scan.finishedScan {
              Button("Continue to Restaurants") {
                if let onContinue {
                  onContinue()
                } else {
                  dismiss()
                  navigation.tab = .review
                }
              }
              .buttonStyle(.borderedProminent)
            } else if scan.authorization == .notDetermined {
              Button("Allow Photo Access") { Task { await scan.requestAccess(store: store) } }
                .buttonStyle(.borderedProminent)
            } else {
              Button(initial ? "Start Scanning" : "Rescan Now") {
                scan.scan(store: store, initial: initial)
              }
              .buttonStyle(.borderedProminent)
            }
            if !initial, (scan.pendingCount ?? 0) > 0 {
              Button("Deep Scan All Photos") { scan.analyze(store: store) }
            }
          }
          if let failure = scan.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        }
        .padding(22).frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
      }.padding(24)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .task { await scan.prepareScreen(store: store) }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await scan.updateCounts(store: store) } }
    }
  }
}
