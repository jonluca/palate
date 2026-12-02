import SwiftUI

struct ProviderImportsView: View {
  var body: some View {
    SettingsUI.Page {
      SettingsUI.Card {
        SettingsUI.Row(
          title: "Reservation Providers", detail: "Import past reservations as confirmed visits",
          symbol: "fork.knife.circle.fill", color: SettingsUI.resy)
      }
      SettingsUI.Section("Providers") {
        ForEach([ReservationProvider.resy, .tock, .openTable]) { provider in
          SettingsUI.Destination(
            title: "Import from \(provider.rawValue)",
            detail: "Add past reservations as confirmed visits",
            symbol: "fork.knife.circle.fill", color: provider.brandColor
          ) {
            ProviderReviewView(provider: provider)
          }
        }
      }
    }.navigationTitle("Reservation Imports").navigationBarTitleDisplayMode(.inline).toolbar(
      .hidden, for: .tabBar)
  }
}

extension ReservationProvider {
  var brandColor: Color {
    switch self {
    case .resy: SettingsUI.resy
    case .tock: SettingsUI.ink
    case .openTable: SettingsUI.openTable
    }
  }
}
