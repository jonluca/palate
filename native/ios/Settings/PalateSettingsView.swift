import SwiftUI

struct PalateSettingsView: View {
  @Environment(PalateStore.self) private var store
  var body: some View {
    List {
      Section("Daily use") {
        NavigationLink {
          JournalVisitsView()
        } label: {
          Label("All Visits", systemImage: "photo.on.rectangle.angled")
        }
        NavigationLink {
          JournalQuickActionsView()
        } label: {
          Label("Quick Actions", systemImage: "bolt.fill")
        }
        NavigationLink {
          ProviderImportsView()
        } label: {
          Label("Reservation Imports", systemImage: "fork.knife.circle")
        }
        NavigationLink {
          PhotoDeepScanView()
        } label: {
          Label("Deep Scan", systemImage: "viewfinder")
        }
      }
      Section("Calendar") {
        NavigationLink {
          CalendarSettingsView()
        } label: {
          Label("Calendar Settings", systemImage: "calendar")
        }
        NavigationLink {
          CalendarImportView()
        } label: {
          Label("Import Reservations", systemImage: "calendar.badge.plus")
        }
      }
      Section("Advanced") {
        NavigationLink {
          AdvancedSettingsView()
        } label: {
          Label("Advanced Settings", systemImage: "slider.horizontal.3")
        }
      }
      Section("About") {
        LabeledContent(
          "Palate",
          value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "")
      }
    }.navigationTitle("Settings").refreshable { store.changed() }
  }
}
