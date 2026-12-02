import SwiftUI

struct ProviderImportsView: View {
  var body: some View {
    List(ReservationProvider.allCases) { provider in
      NavigationLink {
        ProviderReviewView(provider: provider)
      } label: {
        Label(provider.rawValue, systemImage: "calendar.badge.clock")
      }
    }
    .navigationTitle("Reservation Imports")
  }
}
