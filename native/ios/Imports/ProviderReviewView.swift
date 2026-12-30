import SwiftUI

struct ProviderReviewView: View {
  @Environment(PalateStore.self) private var store
  let provider: ReservationProvider
  @State private var guide = ReservationGuideReader()
  @State private var browser: ReservationBrowser?
  @State private var bookings: [ProviderBooking]?
  @State private var busy = false
  @State private var automaticFailure: String?
  @State private var message: String?
  @State private var error: String?
  @State private var operation: Task<Void, Never>?

  @State private var captured = 0
  @State private var reviewSummary: (invalid: Int, confirmed: Int, dismissed: Int)?
  @State private var confirmAll = false

  var body: some View {
    VStack(spacing: 12) {
      SettingsUI.Card {
        HStack(spacing: 12) {
          Image(systemName: "fork.knife.circle.fill").font(.system(size: 26)).foregroundStyle(
            provider.brandColor
          )
          .frame(width: 48, height: 48).background(provider.brandColor.opacity(0.15), in: .circle)
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
              Text(provider.rawValue).font(.headline)
              let color: Color =
                bookings != nil || browser?.showsSignedInHistory == true ? .green : .orange
              Text(badge).font(.caption2.weight(.semibold)).foregroundStyle(color)
                .padding(.horizontal, 6).padding(.vertical, 3).background(
                  color.opacity(0.15), in: .capsule)
            }
            Text(status).font(.footnote).foregroundStyle(SettingsUI.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
          Button {
            reload()
          } label: {
            Image(systemName: "arrow.clockwise").frame(width: 36, height: 36)
          }
          .accessibilityLabel("Reload provider page").disabled(busy)
        }
        if let bookings {
          HStack {
            Text("Pending approval")
            Spacer()
            Text("\(bookings.count) / \(captured)")
          }.font(.caption)
          ProgressView(value: Double(bookings.count), total: Double(max(captured, 1))).tint(
            provider.brandColor)
          if let summary = reviewSummary {
            if summary.invalid > 0 {
              Text("\(summary.invalid) captured reservations were unreadable.").font(.caption)
            }
            if summary.confirmed > 0 {
              Text("\(summary.confirmed) reservations map to existing confirmed visits.").font(
                .caption)
            }
            if summary.dismissed > 0 {
              Text("\(summary.dismissed) previously reviewed reservations were hidden.").font(
                .caption)
            }
          }
          SettingsUI.Action(
            title: "Approve All (\(bookings.count))",
            symbol: "checkmark.circle.fill", prominent: true
          ) { confirmAll = true }
          .disabled(busy || bookings.isEmpty)
        } else {
          if busy {
            if let browser, browser.capturedCount > 0 {
              ProgressView("Fetching history · \(browser.capturedCount.formatted()) read").font(
                .footnote)
            } else {
              ProgressView("Reading history…").font(.footnote)
            }
          }
          SettingsUI.Action(title: fetchTitle, symbol: "list.bullet.rectangle", prominent: true) {
            guard let browser else { return }
            if browser.onProvider { fetch(browser) } else { reload() }
          }.disabled(
            busy || browser == nil || (provider == .resy && browser?.showsSignedInHistory != true))
        }
      }
      if let bookings {
        review(bookings)
      } else if let browser {
        ReservationWebView(browser: browser).clipShape(.rect(cornerRadius: 16))
          .overlay {
            if let failure = browser.loadError {
              ContentUnavailableView {
                Label("Couldn’t open \(provider.rawValue)", systemImage: "wifi.exclamationmark")
              } description: {
                Text(failure)
              } actions: {
                Button("Reload") { reload() }
              }
              .frame(maxWidth: .infinity, maxHeight: .infinity).background(SettingsUI.surface)
            } else if browser.loading {
              ProgressView().tint(provider.brandColor).frame(
                maxWidth: .infinity, maxHeight: .infinity
              )
              .background(SettingsUI.surface)
            }
          }.clipShape(.rect(cornerRadius: 16))
      } else {
        ProgressView().frame(maxHeight: .infinity)
      }
    }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12).background(
      SettingsUI.background
    )
    .navigationTitle("Import from \(provider.rawValue)").navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .alert("Approve All \(provider.rawValue) Reservations", isPresented: $confirmAll) {
      Button("Cancel", role: .cancel) {}
      Button("Approve All") { apply(bookings ?? [], dismiss: false) }
    } message: {
      Text(
        "Import these approved reservations as confirmed visits? Existing imports and overlapping visits will be deduped."
      )
    }
    .task {
      guard browser == nil, bookings == nil else { return }
      do {
        let saved = try await ReservationImport.savedReview(
          provider: provider, database: store.database)
        try Task.checkCancellation()
        if !saved.isEmpty {
          captured = saved.count
          bookings = saved
          message = "Saved for review on this device."
          return
        }
      } catch {
        if Task.isCancelled { return }
        self.error = error.localizedDescription
      }
      browser = ReservationBrowser(provider: provider)
    }
    .onChange(of: browser?.historyPage) { _, page in
      if let page, page > 0 { readOpenedHistory() }
    }
    .onChange(of: browser?.showsSignedInHistory) { _, ready in
      if ready == true { readOpenedHistory() }
    }
    .onDisappear { operation?.cancel() }
    .alert(
      "Reservation import",
      isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    ) {
      Button("OK") { error = nil }
    } message: {
      Text(error ?? "")
    }
  }

  private var badge: String {
    if bookings != nil { return "Ready to review" }
    if provider == .resy {
      return browser?.showsSignedInHistory == true ? "Signed in" : "Needs sign-in"
    }
    return "Needs history"
  }

  private var fetchTitle: String {
    if provider == .resy {
      return browser?.showsSignedInHistory == true ? "Review Reservation History" : "Sign In First"
    }
    return "Open History First"
  }

  private var status: String {
    if let rows = bookings {
      if rows.isEmpty {
        return "Reviewed \(captured) captured reservation\(captured == 1 ? "" : "s")."
      }
      return
        "Review \(rows.count) captured reservation\(rows.count == 1 ? "" : "s") before importing."
    }
    if busy { return "Preparing reservations for review..." }
    if let automaticFailure { return automaticFailure }
    switch provider {
    case .resy:
      return browser?.showsSignedInHistory == true
        ? "Signed in. Fetch your past reservations to review them before importing."
        : "Sign in to Resy below. Palate will detect the session without saving your password."
    case .tock:
      return
        "Sign in to Tock below. Palate will read your past reservation history from the signed-in page."
    case .openTable:
      return
        "Sign in to OpenTable below. Palate will read your dining dashboard and booking details from the signed-in page."
    }
  }

  private func reload() {
    bookings = nil
    captured = 0
    reviewSummary = nil
    automaticFailure = nil
    message = nil
    if let browser {
      browser.webView.load(URLRequest(url: provider.account))
    } else {
      browser = ReservationBrowser(provider: provider)
    }
  }

  private func review(_ rows: [ProviderBooking]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        if rows.isEmpty {
          ContentUnavailableView(
            "Review complete", systemImage: "checkmark.circle.fill",
            description: Text(
              "All captured \(provider.rawValue) reservations have been imported or dismissed. Reload the provider page to check for new reservations."
            ))
        }
        let groups = Dictionary(grouping: rows) {
          Calendar.current.dateInterval(of: .month, for: $0.date)?.start ?? $0.date
        }
        ForEach(groups.keys.sorted(by: >), id: \.self) { month in
          SettingsUI.Section(month.formatted(.dateTime.month(.wide).year())) {
            ForEach((groups[month] ?? []).sorted { $0.date > $1.date }) { booking in
              SettingsUI.Card {
                SettingsUI.Row(
                  title: booking.restaurantName,
                  detail: booking.date.formatted(date: .abbreviated, time: .shortened),
                  symbol: "fork.knife", color: provider.brandColor)
                if let address = booking.address {
                  Label(address, systemImage: "mappin").font(.caption)
                }
                if let match = booking.match {
                  Label(
                    "Michelin: "
                      + [match.name, match.award].filter { !$0.isEmpty }.joined(separator: " · "),
                    systemImage: "star.fill"
                  )
                  .foregroundStyle(.red).font(.caption)
                }
                HStack {
                  Text(provider.rawValue)
                  if let partySize = booking.partySize {
                    Label("Party of \(partySize)", systemImage: "person.2")
                  }
                }.font(.caption).foregroundStyle(.secondary)
                if !booking.located {
                  Text("Location unavailable").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                  SettingsUI.Action(title: "Dismiss", symbol: "xmark.circle", color: .gray) {
                    apply([booking], dismiss: true)
                  }
                  SettingsUI.Action(title: "Approve", symbol: "plus.circle.fill", prominent: true) {
                    apply([booking], dismiss: false)
                  }
                }
              }
            }
          }
        }
      }.padding(.vertical, 5)
    }.disabled(busy)
  }

  private func readOpenedHistory() {
    guard let browser, provider != .resy, bookings == nil, !busy else { return }
    fetch(browser, automatic: true)
  }

  private func fetch(_ browser: ReservationBrowser, automatic: Bool = false) {
    guard !busy else { return }
    busy = true
    automaticFailure = nil
    operation = Task {
      defer { busy = false }
      do {
        try await store.withDataOperation {
          let rows = try await browser.read()
          let prepared = try await ReservationHistory.review(rows, in: store.database, guide: guide)
          let found = prepared.rows
          try Task.checkCancellation()
          try await ReservationImport.saveReview(
            found, provider: provider, database: store.database)
          try Task.checkCancellation()
          reviewSummary = (
            prepared.invalid + browser.unreadableCount, prepared.confirmed, prepared.dismissed
          )
          captured = found.count
          bookings = found
          message = "\(found.count) to review from \(rows.count) past reservations."
        }
      } catch {
        guard !Task.isCancelled else { return }
        if automatic {
          automaticFailure = error.localizedDescription
        } else {
          self.error = error.localizedDescription
        }
      }
    }
  }

  private func apply(_ rows: [ProviderBooking], dismiss: Bool) {
    guard !busy else { return }
    busy = true
    operation = Task {
      defer { busy = false }
      do {
        let (completed, unavailable) = try await store.withDataOperation {
          var candidates = rows
          if !dismiss {
            let missing = rows.filter { !$0.located }
            if !missing.isEmpty {
              let retry = try await ReservationHistory.review(
                missing, in: store.database, guide: guide)
              let resolved = Dictionary(retry.rows.map { ($0.sourceEventId, $0) }, uniquingKeysWith: { first, _ in first })
              candidates = rows.map { resolved[$0.sourceEventId] ?? $0 }
            }
          }
          let completed = try await ReservationImport.apply(
            candidates, provider: provider, dismiss: dismiss, database: store.database)
          return (completed, candidates.filter { !$0.located && !completed.contains($0.id) }.count)
        }
        if !completed.isEmpty { store.changed() }
        bookings?.removeAll { completed.contains($0.id) }
        message =
          dismiss ? "Dismissed \(completed.count)." : "Processed \(completed.count) reservations."
        if !dismiss && unavailable > 0 {
          message =
            "\(completed.count) processed. Location unavailable for \(unavailable). Try approving again later."
        }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
