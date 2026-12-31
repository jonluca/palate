import EventKit
import SwiftUI

struct CalendarImportView: View {
  @Environment(PalateStore.self) private var store
  private enum Phase {
    case needsAccess, loading, failed
    case ready([CalendarCandidate])
  }

  @State private var phase: Phase = PalateCalendar.authorized ? .loading : .needsAccess
  @State private var selections: [String: String] = [:]
  @State private var loadTask: Task<Void, Never>?
  @State private var progress: PalateCalendar.ImportProgress? = .preparing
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
                await load().value
              }
            }
          }
        case .loading:
          progressView
        case .failed:
          Button("Retry calendar matching") { load(refresh: true) }
        case .ready(let candidates):
          if loadTask != nil { progressView }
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
              ) {
                if candidates.count == 1 {
                  accept(candidates)
                } else {
                  pendingImport = candidates
                }
              }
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
      .disabled(busy)
      .task { await load().value }
      .onDisappear { cancelLoad() }
      .refreshable {
        await PalateCalendar.shared.invalidate()
        await load(refresh: true).value
      }
      .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        load(refresh: true, debounce: true)
      }
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      ) { _ in load(refresh: true, debounce: true) }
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

  @ViewBuilder private var progressView: some View {
    switch progress {
    case nil: EmptyView()
    case .preparing: ProgressView("Checking saved reservations…")
    case .readingRanges(let done, let total):
      countedProgress("Reading calendar date ranges", done, total)
    case .readingDetails(let done, let total):
      countedProgress("Checking reservation details by date range", done, total)
    case .checkingTitles(let done, let total):
      countedProgress("Checking unique event titles", done, total)
    case .readingGuide: ProgressView("Opening the Michelin guide…")
    case .indexingGuide(let done, let total):
      countedProgress("Indexing restaurant names", done, total)
    case .checkingVisits: ProgressView("Checking for existing visits…")
    }
  }

  private func countedProgress(_ title: String, _ done: Int, _ total: Int) -> some View {
    ProgressView(value: Double(done), total: Double(total)) {
      Text(title)
    } currentValueLabel: {
      Text("\(done.formatted()) of \(total.formatted())").monospacedDigit()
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
            cancelLoad()
            removeCandidate(item)
          }
        }
        SettingsUI.Action(title: "Import", symbol: "plus.circle.fill", prominent: true) {
          accept([item])
        }
      }
    }
  }

  private func removeCandidate(_ item: CalendarCandidate) {
    if case .ready(let items) = phase { phase = .ready(items.filter { $0.id != item.id }) }
    selections[item.id] = nil
  }

  private func cancelLoad() {
    loadTask?.cancel()
    loadTask = nil
  }

  @discardableResult
  private func load(
    refresh: Bool = false, debounce: Bool = false, showProgress: Bool = true
  ) -> Task<Void, Never> {
    let previous = loadTask
    cancelLoad()
    progress = showProgress ? .preparing : nil
    switch phase {
    case .needsAccess, .failed:
      phase = PalateCalendar.authorized ? .loading : .needsAccess
    case .ready, .loading: break
    }
    let task = Task {
      // An in-flight synchronous EventKit query can outlive cancellation.
      // Let its readers close before starting another four.
      await previous?.value
      if debounce { try? await Task.sleep(for: .milliseconds(150)) }
      guard !Task.isCancelled else { return }
      await readCandidates(refresh: refresh)
      if !Task.isCancelled { loadTask = nil }
    }
    loadTask = task
    return task
  }

  private func readCandidates(refresh: Bool) async {
    do {
      let items = try await PalateCalendar.shared.candidates(store: store, refresh: refresh) { update in
        if !Task.isCancelled, progress != nil { progress = update }
      }
      guard !Task.isCancelled else { return }
      if PalateCalendar.authorized {
        phase = .ready(items)
      } else {
        phase = .needsAccess
        pendingImport = nil
      }
    } catch {
      guard !Task.isCancelled else { return }
      if case .loading = phase { phase = .failed }
      message = error.localizedDescription
    }
  }
  private func accept(_ items: [CalendarCandidate]) {
    let choices = selections
    perform {
      let count = try await PalateCalendar.shared.accept(items, selections: choices, store: store)
      if count > 0 { PalateReporting.event(.calendarImported(count)) }
      if items.count == 1 {
        if count > 0 { removeCandidate(items[0]) }
        // A new visit can also rule out other matches at the same restaurant.
        load(refresh: true, showProgress: false)
        return
      }
      await load(refresh: true).value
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
