import SwiftUI

struct PalateSettingsView: View {
  @Environment(PalateStore.self) private var store

  @Environment(PhotoScanCoordinator.self) private var scan

  var body: some View {
    SettingsUI.Page(spacing: 24) {
      SettingsUI.Heading(title: "Settings", subtitle: "Manage your data and view stats")
      SettingsUI.Section("Daily Use") {
        SettingsUI.Destination(
          title: "Visit History", detail: "Browse and filter every saved restaurant visit",
          symbol: "photo.stack", color: SettingsUI.violet
        ) { JournalVisitsView() }
        SettingsUI.Destination(
          title: "Review Shortcuts", detail: "Speed up review with batch actions and filters",
          symbol: "bolt.fill", color: SettingsUI.amber
        ) { JournalQuickActionsView() }
        SettingsUI.Destination(
          title: "Reservation Imports", detail: "Import from Resy, Tock, and OpenTable",
          symbol: "fork.knife.circle.fill", color: SettingsUI.resy
        ) { ProviderImportsView() }
        PhotoDeepScanView()
      }
      SettingsUI.Section("Calendar") { CalendarSettingsView() }
      SettingsUI.Section("Advanced") {
        SettingsUI.Destination(
          title: "Advanced Settings", detail: "Power-user tools, cleanup, and reset controls",
          symbol: "slider.horizontal.3", color: SettingsUI.purple
        ) { AdvancedSettingsView() }
      }
      SettingsUI.Section("About") {
        SettingsUI.Card {
          SettingsUI.Row(
            title: "Created by JonLuca", detail: "Organize your food memories",
            symbol: "person.fill", color: .blue)
          Link(destination: URL(string: "https://github.com/jonluca/photo-foodie")!) {
            HStack {
              Image(systemName: "link").foregroundStyle(.blue)
              Text("View on GitHub").font(.subheadline)
              Spacer()
              Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(12).background(SettingsUI.background, in: .rect(cornerRadius: 12))
          }.buttonStyle(.plain)
        }
      }
    }
    .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline).toolbar(
      .hidden, for: .navigationBar
    )
    .task(id: store.revision) { await scan.updatePendingCount(store: store) }
    .refreshable { store.changed() }
  }
}
