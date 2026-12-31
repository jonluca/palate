import EventKit
import SwiftUI

struct CalendarImportView: View {
  @Environment(PalateStore.self) private var store
  private enum Phase {
    case needsAccess, loading
    case ready([CalendarCandidate])
  }

  @State private var phase: Phase = PalateCalendar.authorized ? .loading : .needsAccess
  @State private var selections: [String: String] = [:]
  @State private var loadGeneration = 0
  @State private var busy = false
  @State private var pendingImport: [CalendarCandidate]?
  @State private var message: String?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        SettingsUI.Heading(
          title: "Calendar Imports", subtitle: "Import restaurant reservations from your calendar")
        switch phase {
        case .needsAccess:
          SettingsUI.Card {
            CalendarAccessView {
              perform {
                _ = try await PalateCalendar.shared.request()
                await load()
              }
            }
          }
        case .loading:
          ProgressView("Checking calendar reservations…")
        case .ready(let candidates):
          if candidates.isEmpty {
            VStack(spacing: 12) {
              Image(systemName: "checkmark.circle.fill").font(.system(size: 48)).foregroundStyle(
                .green
              )
              .frame(width: 84, height: 84).background(.green.opacity(0.12), in: .circle)
              Text("No reservations to import").font(.title2.bold())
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
              ) { pendingImport = candidates }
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
      .alert(
        "Import All Calendar Events",
        isPresented: $pendingImport.isPresent(),
        presenting: pendingImport
      ) { items in
        Button("Cancel", role: .cancel) {}
        Button("Import All") { accept(items) }
      } message: { items in
        Text("Create \(items.count.formatted()) visits from the matching calendar events?")
      }
      .alert(
        "Calendar Import",
        isPresented: $message.isPresent()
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
        let selected = item.selectedRestaurantID(in: selections)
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
                systemName: selected == restaurant.id ? "checkmark.circle.fill" : "circle"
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
            selected == restaurant.id ? "Selected" : "Unselected")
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
          perform {
            try await PalateCalendar.shared.dismiss(item.id, store: store)
            loadGeneration += 1
            if case .ready(let items) = phase { phase = .ready(items.filter { $0.id != item.id }) }
            selections[item.id] = nil
          }
        }
        SettingsUI.Action(title: "Import", symbol: "plus.circle.fill", prominent: true) {
          accept([item])
        }
      }
    }
  }

  private func load(refresh: Bool = false) async {
    loadGeneration += 1
    let generation = loadGeneration
    do {
      let items = try await PalateCalendar.shared.candidates(store: store, refresh: refresh)
      guard generation == loadGeneration, !Task.isCancelled else { return }
      if PalateCalendar.authorized {
        phase = .ready(items)
      } else {
        phase = .needsAccess
        pendingImport = nil
      }
    } catch {
      guard generation == loadGeneration, !Task.isCancelled else { return }
      if case .loading = phase { phase = .ready([]) }
      message = error.localizedDescription
    }
  }
  private func accept(_ items: [CalendarCandidate]) {
    let choices = selections
    perform {
      let count = try await PalateCalendar.shared.accept(items, selections: choices, store: store)
      if count > 0 { PalateReporting.event(.calendarImported(count)) }
      await load()
      message = "\(count) visits imported."
    }
  }

  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do { try await store.withDataOperation(action) } catch { message = error.localizedDescription }
    }
  }
}
