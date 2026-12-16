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
  @State private var requesting = false

  var body: some View {
    GeometryReader { bounds in
      ScrollView {
        VStack(spacing: 24) {
          VStack(spacing: 8) {
            let color: Color = initial ? .blue : .orange
            Image(systemName: initial ? "camera.viewfinder" : "arrow.triangle.2.circlepath")
              .font(.system(size: 40)).foregroundStyle(color).frame(width: 80, height: 80)
              .background(color.opacity(0.15), in: .circle).padding(.bottom, 16)
            Text(initial ? "Scan Your Photos" : "Rescan Photos").font(.largeTitle.bold())
            Text(
              initial
                ? "We'll scan your library for restaurant moments and organize them automatically."
                : "Scan again to find any new photos from restaurant visits."
            )
            .font(.body).foregroundStyle(SettingsUI.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: 320)
          }.padding(.bottom, initial ? 24 : 8)
          if !scan.hasAccess {
            SettingsUI.Card {
              SettingsUI.Row(
                title: "Permission Required",
                detail: "Photo library access is needed to scan your photos.",
                symbol: "exclamationmark.triangle", color: .yellow)
              SettingsUI.Action(title: "Grant Permission", prominent: true) {
                if scan.authorization == .restricted || scan.authorization == .denied {
                  if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } else {
                  requesting = true
                  Task {
                    await scan.requestAccess(store: store)
                    requesting = false
                  }
                }
              }.disabled(requesting)
            }
          } else if !initial || !scan.finishedScan {
            SettingsUI.Card {
              if let count = scan.libraryCount {
                SettingsUI.Row(
                  title: "\(count.formatted()) Photos", detail: scanStatus, symbol: "photo.stack",
                  color: .green)
              }
              if scan.activity == .manual || scan.activity == .vision || scan.activity == .automatic
              {
                ProgressView(value: scan.fraction).accessibilityLabel(scan.detail)
                Text(scan.detail).font(.subheadline)
                if let pace = scan.pace { Text(pace).font(.caption).foregroundStyle(.secondary) }
                Button("Pause", action: scan.cancel)
              } else {
                if let message = scan.message, scan.activity != .automatic {
                  Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if !scan.finishedScan {
                  SettingsUI.Action(
                    title: initial ? "Start Scanning" : "Rescan Now", prominent: true
                  ) { scan.scan(store: store, initial: initial) }
                  .disabled(scan.isWorking)
                }
                if !initial, (scan.pendingCount ?? 0) > 0 {
                  SettingsUI.Action(title: "Deep Scan All Photos") {
                    scan.analyze(store: store, completesScan: true)
                  }
                  .disabled(scan.isWorking)
                }
              }
              if let failure = scan.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
          }
          if scan.finishedScan {
            SettingsUI.Action(title: "Continue to Restaurants", prominent: true) {
              if let onContinue {
                onContinue()
              } else {
                dismiss()
                navigation.tab = .review
              }
            }
          } else if !initial && scan.activity != .manual && scan.activity != .vision {
            Button("Go Back") { dismiss() }.padding(8)
          }
        }.frame(maxWidth: .infinity)
          .padding(.horizontal, 24).padding(.vertical, initial ? 40 : 24)
          .frame(minHeight: bounds.size.height, alignment: initial ? .top : .center)
      }.background(SettingsUI.background)
    }.toolbar(.hidden, for: .navigationBar, .tabBar)
      .task { await scan.prepareScreen(store: store) }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { Task { await scan.updateCounts(store: store) } }
      }
  }
  private var scanStatus: String {
    if scan.activity == .automatic { return "Updating photos…" }
    if scan.activity == .vision { return "Deep scanning…" }
    if scan.activity == .manual { return "Scanning…" }
    return scan.finishedScan ? "Scan complete" : "Ready to scan"
  }
}
