import EventKit
import SwiftUI

struct CalendarImportView: View {
  @Environment(PalateStore.self) private var store
  @State private var candidates: [CalendarCandidate] = []
  @State private var selections: [String: String] = [:]
  @State private var loading = true
  @State private var busy = false
  @State private var confirmAll = false
  @State private var message: String?
  var body: some View {
    List {
      if !PalateCalendar.authorized { Section { CalendarSelectionView() } }
      if loading {
        ProgressView("Checking calendar reservations…")
      } else if candidates.isEmpty {
        ContentUnavailableView(
          "No reservations to import", systemImage: "calendar.badge.checkmark",
          description: Text("Past calendar reservations that match the Michelin guide appear here.")
        )
      }
      ForEach(candidates) { item in
        Section {
          Text(item.event.title).font(.headline)
          Text(
            Date(timeIntervalSince1970: item.event.startDateMs / 1000),
            format: .dateTime.month().day().year().hour().minute()
          ).foregroundStyle(.secondary)
          if let location = item.event.location, !location.isEmpty {
            Label(location, systemImage: "mappin").font(.caption)
          }
          if item.restaurants.count > 1 {
            Picker(
              "Restaurant",
              selection: Binding(get: { selected(item) }, set: { selections[item.id] = $0 })
            ) {
              ForEach(item.restaurants) { Text("\($0.name) · \($0.location)").tag($0.id) }
            }
          } else if let restaurant = item.restaurants.first {
            Text("\(restaurant.name) · \(restaurant.award)")
          }
          HStack {
            Button("Import") { accept([item]) }
            Spacer()
            Button("Dismiss", role: .destructive) {
              Task {
                busy = true
                defer { busy = false }
                do {
                  try await PalateCalendar.shared.dismiss(item.id, store: store)
                  candidates.removeAll { $0.id == item.id }
                } catch { message = error.localizedDescription }
              }
            }
          }.buttonStyle(.borderless)
        }
      }
    }.navigationTitle("Calendar Import")
      .toolbar { if !candidates.isEmpty { Button("Import All") { confirmAll = true } } }
      .disabled(busy).task { await load() }.refreshable {
        await PalateCalendar.shared.invalidate()
        await load()
      }
      .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        Task { await load() }
      }
      .confirmationDialog("Import \(candidates.count) reservations?", isPresented: $confirmAll) {
        Button("Import All") { accept(candidates) }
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
  private func selected(_ item: CalendarCandidate) -> String {
    selections[item.id] ?? item.restaurants.first?.id ?? ""
  }
  private func load() async {
    do { candidates = try await PalateCalendar.shared.candidates(store: store) } catch {
      message = error.localizedDescription
    }
    loading = false
  }
  private func accept(_ items: [CalendarCandidate]) {
    let choices = items.map { ($0, selected($0)) }
    Task {
      busy = true
      defer { busy = false }
      do {
        let count = try await PalateCalendar.shared.accept(choices, store: store)
        if count > 0 { PalateReporting.event("calendar_imported", fields: ["event_count": count]) }
        await load()
        message = "\(count) visits imported."
      } catch { message = error.localizedDescription }
    }
  }
}
