import EventKit
import SwiftUI

struct CalendarImportView: View {
  @Environment(PalateStore.self) private var store
  @Environment(\.openURL) private var openURL
  @State private var candidates: [CalendarCandidate] = []
  @State private var selections: [String: String] = [:]
  @State private var loading = true
  @State private var loadGeneration = 0
  @State private var busy = false
  @State private var confirmAll = false
  @State private var message: String?
  @State private var authorized = PalateCalendar.authorized
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        SettingsUI.Heading(
          title: "Calendar Imports", subtitle: "Import restaurant reservations from your calendar")
        if !authorized {
          SettingsUI.Card {
            SettingsUI.Row(
              title: "Calendar Integration",
              detail: "Grant access to sync and export calendar events", symbol: "calendar",
              color: .blue)
            SettingsUI.Action(title: "Grant Calendar Access", symbol: "calendar") {
              let status = EKEventStore.authorizationStatus(for: .event)
              if status == .denied || status == .restricted {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
              } else {
                Task {
                  do {
                    _ = try await PalateCalendar.shared.request()
                    await load()
                  } catch { message = error.localizedDescription }
                }
              }
            }
          }
        }
        if loading {
          ProgressView("Checking calendar reservations…")
        } else if candidates.isEmpty {
          VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 48)).foregroundStyle(
              .green
            )
            .frame(width: 84, height: 84).background(.green.opacity(0.12), in: .circle)
            Text("All Caught Up!").font(.title2.bold())
            Text(
              "You've reviewed all pending visits. Scan your camera roll again to find new restaurant photos."
            )
            .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
          }.frame(maxWidth: .infinity).padding(.vertical, 32)
        } else {
          SettingsUI.Card {
            SettingsUI.Row(
              title: candidates.count.formatted(),
              detail:
                "Calendar event\(candidates.count == 1 ? "" : "s") matching Michelin restaurants",
              symbol: "calendar.badge.checkmark", color: .green)
            SettingsUI.Action(
              title: "Import All (\(candidates.count.formatted()))", symbol: "plus.circle.fill",
              prominent: true
            ) { confirmAll = true }
          }
          let groups = Dictionary(grouping: candidates) { item in
            Calendar.current.dateInterval(
              of: .month, for: Date(timeIntervalSince1970: item.event.startDateMs / 1000))?.start
              ?? .distantPast
          }
          ForEach(groups.keys.sorted(by: >), id: \.self) { month in
            SettingsUI.Section(month.formatted(.dateTime.month(.wide).year())) {
              ForEach(groups[month] ?? []) { item in eventCard(item) }
            }
          }
        }
        if !loading {
          Label(
            candidates.isEmpty
              ? "Tip: Calendar events with restaurant reservation names that match Michelin restaurants will appear here for easy importing."
              : "Tip: These calendar events match Michelin restaurant names. Importing creates visits without photos that you can add to later.",
            systemImage: "lightbulb.fill"
          ).font(.footnote).padding().frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.blue).background(.blue.opacity(0.10), in: .rect(cornerRadius: 12))
        }
      }.padding(16)
    }.background(SettingsUI.background).navigationTitle("Calendar Imports")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar(.hidden, for: .tabBar)
      .disabled(busy).task { await load() }.refreshable {
        await PalateCalendar.shared.invalidate()
        await load()
      }
      .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        Task { await load(refresh: true) }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      ) { _ in Task { await load(refresh: true) } }
      .alert("Import All Calendar Events", isPresented: $confirmAll) {
        Button("Cancel", role: .cancel) {}
        Button("Import All") { accept(candidates, useSelections: false) }
      } message: {
        Text(
          "This will create \(candidates.count.formatted()) visits from calendar events that match Michelin restaurants."
        )
      }
      .alert(
        "Calendar Import",
        isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(message ?? "")
      }
  }
  private func eventCard(_ item: CalendarCandidate) -> some View {
    SettingsUI.Card {
      SettingsUI.Row(
        title: item.event.title,
        detail: Date(timeIntervalSince1970: item.event.startDateMs / 1000).formatted(
          date: .abbreviated, time: .shortened),
        symbol: "calendar", color: .blue)
      if let location = item.event.location, !location.isEmpty {
        Label(location, systemImage: "mappin").font(.caption)
      }
      if item.restaurants.count > 1 {
        Label(
          "\(item.restaurants.count) matching Michelin restaurants found",
          systemImage: "list.bullet"
        ).font(.caption)
        ForEach(item.restaurants) { restaurant in
          Button {
            selections[item.id] = restaurant.id
          } label: {
            HStack {
              Image(
                systemName: selected(item) == restaurant.id ? "checkmark.circle.fill" : "circle"
              ).foregroundStyle(.blue)
              VStack(alignment: .leading) {
                Text(restaurant.name).font(.subheadline.weight(.medium))
                Text(
                  [restaurant.award, restaurant.location].filter { !$0.isEmpty }.joined(
                    separator: " · ")
                ).font(.caption)
              }
              Spacer()
            }.padding(8).contentShape(.rect)
          }.buttonStyle(.plain).accessibilityValue(
            selected(item) == restaurant.id ? "Selected" : "Unselected")
        }
      } else if let restaurant = item.restaurants.first {
        NavigationLink {
          JournalRestaurantView(id: restaurant.id)
        } label: {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Label("Matches Michelin Restaurant", systemImage: "checkmark.circle.fill")
              Spacer()
              Image(systemName: "chevron.right")
            }.font(.caption)
            Text(restaurant.name).font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
            if !restaurant.award.isEmpty { Label(restaurant.award, systemImage: "star.fill") }
            if !restaurant.location.isEmpty { Label(restaurant.location, systemImage: "mappin") }
            if !restaurant.address.isEmpty { Text(restaurant.address) }
            if !restaurant.cuisine.isEmpty { Label(restaurant.cuisine, systemImage: "fork.knife") }
          }.font(.caption).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
            SettingsUI.background, in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain)
      }
      HStack {
        SettingsUI.Action(title: "Dismiss", symbol: "xmark.circle", color: .gray) {
          Task {
            busy = true
            defer { busy = false }
            do {
              try await store.withDataOperation {
                try await PalateCalendar.shared.dismiss(item.id, store: store)
              }
              candidates.removeAll { $0.id == item.id }
            } catch { message = error.localizedDescription }
          }
        }
        SettingsUI.Action(title: "Import", symbol: "plus.circle.fill", prominent: true) {
          accept([item])
        }
      }
    }
  }

  private func selected(_ item: CalendarCandidate) -> String {
    selections[item.id] ?? item.restaurants.first?.id ?? ""
  }
  private func load(refresh: Bool = false) async {
    loadGeneration += 1
    let generation = loadGeneration
    do {
      let items = try await PalateCalendar.shared.candidates(store: store, refresh: refresh)
      guard generation == loadGeneration, !Task.isCancelled else { return }
      authorized = PalateCalendar.authorized
      candidates = items
    } catch {
      guard generation == loadGeneration, !Task.isCancelled else { return }
      message = error.localizedDescription
    }
    loading = false
  }
  private func accept(_ items: [CalendarCandidate], useSelections: Bool = true) {
    let choices = items.map { ($0, useSelections ? selected($0) : $0.restaurants.first?.id ?? "") }
    Task {
      busy = true
      defer { busy = false }
      do {
        let count = try await store.withDataOperation {
          try await PalateCalendar.shared.accept(choices, store: store)
        }
        if count > 0 { PalateReporting.event("calendar_imported", fields: ["event_count": count]) }
        await load()
        message = "\(count) visits imported."
      } catch { message = error.localizedDescription }
    }
  }
}
