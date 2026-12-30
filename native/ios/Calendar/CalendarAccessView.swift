import EventKit
import SwiftUI

struct CalendarAccessView: View {
  @Environment(\.openURL) private var openURL
  let request: () -> Void

  var body: some View {
    SettingsUI.Row(
      title: "Calendar Integration", detail: "Grant access to sync and export calendar events",
      symbol: "calendar", color: .blue)
    SettingsUI.Action(title: "Grant Calendar Access", symbol: "calendar") {
      let status = EKEventStore.authorizationStatus(for: .event)
      if status == .denied || status == .restricted {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
      } else {
        request()
      }
    }
  }
}
