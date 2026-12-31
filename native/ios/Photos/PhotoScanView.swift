import PhotosUI
import SwiftUI

struct PhotoScanView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PhotoScanCoordinator.self) private var scan
  @Environment(\.dismiss) private var dismiss
  @Environment(PalateNavigation.self) private var navigation
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  var onContinue: (() -> Void)?
  private var initial: Bool { onContinue != nil }
  @State private var requesting = false

  var body: some View {
    GeometryReader { bounds in
      ScrollView {
        VStack(spacing: 24) {
          let (symbol, heading, action, color, detail) = initial
            ? ("camera.viewfinder", "Scan Your Photos", "Start Scanning", Color.blue,
               "We'll scan your library for restaurant moments and organize them automatically.")
            : ("arrow.triangle.2.circlepath", "Rescan Photos", "Rescan Now", Color.orange,
               "Scan again to find any new photos from restaurant visits.")
          VStack(spacing: 8) {
            Image(systemName: symbol)
              .font(.system(size: 40)).foregroundStyle(color).frame(width: 80, height: 80)
              .background(color.opacity(0.15), in: .circle).padding(.bottom, 16)
            Text(heading).font(.largeTitle.bold())
            Text(detail).font(.body).foregroundStyle(SettingsUI.secondary)
              .multilineTextAlignment(.center).frame(maxWidth: 320)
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
              let title = scan.activity?.title
              if let count = scan.libraryCount {
                SettingsUI.Row(
                  title: "\(count.formatted()) Photos",
                  detail: title ?? (scan.finishedScan ? "Scan complete" : "Ready to scan"),
                  symbol: "photo.stack", color: .green)
              }
              if title != nil {
                let progress = scan.progress
                ProgressView(value: progress.fraction).accessibilityLabel(progress.detail)
                Text(progress.detail).font(.subheadline)
                if let pace = progress.pace { Text(pace).font(.caption).foregroundStyle(.secondary) }
                Button("Pause", action: scan.cancel)
              } else {
                if case .message(let message) = scan.notice {
                  Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if !scan.finishedScan {
                  SettingsUI.Action(title: action, prominent: true) {
                    scan.start(initial ? .initial : .rescan, store: store)
                  }.disabled(scan.isWorking)
                }
                if !initial, (scan.pendingCount ?? 0) > 0 {
                  SettingsUI.Action(title: "Deep Scan All Photos") {
                    scan.start(.deep(completesScan: true), store: store)
                  }
                  .disabled(scan.isWorking)
                }
              }
              if case .failure(let failure) = scan.notice { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
          }
          if scan.finishedScan {
            SettingsUI.Action(title: "Continue to Review", prominent: true) {
              if let onContinue { onContinue() } else { dismiss() }
              navigation.tab = .review
            }
          } else if !initial && (scan.activity == nil || scan.activity == .automatic) {
            Button("Go Back") { dismiss() }.padding(8)
          }
        }.frame(maxWidth: .infinity)
          .padding(.horizontal, 24).padding(.vertical, initial ? 40 : 24)
          .frame(minHeight: bounds.size.height, alignment: initial ? .top : .center)
      }.background(SettingsUI.background)
    }.toolbar(.hidden, for: .navigationBar, .tabBar)
      .onAppear { scan.prepareScreen() }
      .task(id: scenePhase) {
        if scenePhase == .active { await scan.updateCounts(store: store) }
      }
  }
}
