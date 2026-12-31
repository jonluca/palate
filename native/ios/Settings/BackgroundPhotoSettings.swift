import SwiftUI

struct BackgroundPhotoSettings: View {
  @Environment(PhotoScanCoordinator.self) private var scanner
  @State private var status = UIApplication.shared.backgroundRefreshStatus

  var body: some View {
    @Bindable var refresh = scanner.background
    SettingsUI.Card {
      Toggle(isOn: $refresh.enabled) {
        SettingsUI.Row(
          title: "Background Photo Scans", detail: "", symbol: "photo.on.rectangle.angled", color: .blue)
      }
      Text(detail).font(.footnote).foregroundStyle(SettingsUI.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      if refresh.enabled, let date = refresh.lastCheck {
        LabeledContent("Last background check", value: date.formatted(date: .abbreviated, time: .shortened))
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)) { _ in
      status = UIApplication.shared.backgroundRefreshStatus
      if status == .available { refresh.updateSchedule() }
    }
  }

  private var detail: String {
    guard scanner.hasAccess else { return "Allow photo access in iPhone Settings to scan for new visits." }
    guard scanner.background.enabled else { return "Palate checks for new photos when you open the app." }
    if status == .denied {
      return "Background App Refresh is off. Check iPhone Settings and Low Power Mode."
    }
    if scanner.background.schedulingFailed {
      return "Background scans are unavailable right now. Palate will check again when you open the app."
    }
    return "Palate checks new photos on this iPhone and adds visits to Review. iOS chooses when to scan."
  }
}
