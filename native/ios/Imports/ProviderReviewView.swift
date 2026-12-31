import SwiftUI

struct ProviderReviewView: View {
  private enum Screen {
    case restoring
    case account(ReservationBrowser, failure: String? = nil)
    case review(ReservationHistory.Review, total: Int, message: String)
  }

  @Environment(PalateStore.self) private var store
  let provider: ReservationProvider
  @State private var guide = ReservationGuideReader()
  @State private var screen = Screen.restoring
  @State private var operation: Task<Void, Never>?
  @State private var error: String?
  @State private var confirmAll = false
  private var busy: Bool { operation != nil }

  var body: some View {
    VStack(spacing: 12) {
      switch screen {
      case .restoring:
        ProgressView().frame(maxHeight: .infinity).task { await restore() }
      case .account(let browser, let failure):
        account(browser, failure: failure)
      case .review(let review, let total, let message):
        summary(review, total: total)
        bookings(review, message: message)
      }
    }
    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12).background(SettingsUI.background)
    .navigationTitle("Import from \(provider.rawValue)").navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .onDisappear { operation?.cancel() }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func restore() async {
    do {
      let saved = try await ReservationImport.savedReview(provider: provider, database: store.database)
      try Task.checkCancellation()
      if !saved.isEmpty {
        screen = .review(.init(rows: saved), total: saved.count, message: "Saved for review on this device.")
        return
      }
    } catch {
      guard !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
    reload()
  }

  private func reload() {
    if case .account(let browser, _) = screen {
      screen = .account(browser)
      browser.webView.load(URLRequest(url: provider.account))
    } else {
      screen = .account(ReservationBrowser(provider: provider))
    }
  }

  private func header(_ badge: String, _ detail: String, ready: Bool) -> some View {
    HStack(spacing: 12) {
      SettingsUI.Row(title: "\(provider.rawValue) · \(badge)", detail: detail,
                     symbol: "fork.knife.circle.fill", color: ready ? .green : provider.brandColor)
      Button(action: reload) {
        Image(systemName: "arrow.clockwise").frame(width: 36, height: 36)
      }.accessibilityLabel("Reload provider page").disabled(busy)
    }
  }

  @ViewBuilder private func account(_ browser: ReservationBrowser, failure: String?) -> some View {
    let ready = browser.showsSignedInHistory
    let instructions: (badge: String, action: String, text: String) = switch provider {
    case .resy where ready:
      ("Signed in", "Review Reservation History", "Signed in. Fetch your past reservations to review them before importing.")
    case .resy:
      ("Needs sign-in", "Sign In First", "Sign in to Resy below. Palate will detect the session without saving your password.")
    case .tock:
      ("Needs history", "Open History First", "Sign in to Tock below. Palate will read your past reservation history from the signed-in page.")
    case .openTable:
      ("Needs history", "Open History First", "Sign in to OpenTable below. Palate will read your dining dashboard and booking details from the signed-in page.")
    }
    SettingsUI.Card {
      header(instructions.badge, busy ? "Preparing reservations for review..." : failure ?? instructions.text, ready: ready)
      if busy {
        let count = browser.capturedCount
        ProgressView(count == 0 ? "Reading history…" : "Fetching history · \(count.formatted()) read").font(.footnote)
      }
      SettingsUI.Action(title: instructions.action, symbol: "list.bullet.rectangle", prominent: true) {
        if browser.onProvider { fetch(browser) } else { reload() }
      }.disabled(busy || (provider == .resy && !ready))
    }
    ReservationWebView(browser: browser)
      .overlay {
        switch browser.page {
        case .loading:
          ProgressView().tint(provider.brandColor).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsUI.surface)
        case .failed(let reason):
          ContentUnavailableView {
            Label("Couldn’t open \(provider.rawValue)", systemImage: "wifi.exclamationmark")
          } description: {
            Text(reason)
          } actions: {
            Button("Reload", action: reload)
          }.background(SettingsUI.surface)
        case .loaded: EmptyView()
        }
      }
      .clipShape(.rect(cornerRadius: 16))
      .onChange(of: browser.historyPage) { _, _ in
        if provider != .resy { fetch(browser, automatic: true) }
      }
  }

  private func summary(_ review: ReservationHistory.Review, total: Int) -> some View {
    let count = review.rows.count
    let noun = (count == 0 ? total : count) == 1 ? "reservation" : "reservations"
    let status = count == 0 ? "Reviewed \(total) captured \(noun)." : "Review \(count) captured \(noun) before importing."
    return SettingsUI.Card {
      header("Ready to review", status, ready: true)
      LabeledContent("Pending approval", value: "\(count) / \(total)").font(.caption)
      ProgressView(value: Double(count), total: Double(max(total, 1))).tint(provider.brandColor)
      Group {
        if review.invalid > 0 { Text("\(review.invalid) captured reservations were unreadable.") }
        if review.confirmed > 0 { Text("\(review.confirmed) reservations map to existing confirmed visits.") }
        if review.dismissed > 0 { Text("\(review.dismissed) previously reviewed reservations were hidden.") }
      }.font(.caption)
      SettingsUI.Action(title: "Approve All (\(count))", symbol: "checkmark.circle.fill", prominent: true) {
        confirmAll = true
      }.disabled(busy || count == 0)
    }
    .alert("Approve All \(provider.rawValue) Reservations", isPresented: $confirmAll) {
      Button("Cancel", role: .cancel) {}
      Button("Approve All") { apply(review.rows, action: .approved) }
    } message: {
      Text("Import these approved reservations as confirmed visits? Existing imports and overlapping visits will be deduped.")
    }
  }

  private func bookings(_ review: ReservationHistory.Review, message: String) -> some View {
    let groups = Dictionary(grouping: review.rows) {
      Calendar.current.dateInterval(of: .month, for: $0.date)?.start ?? $0.date
    }
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        Text(message).font(.caption).foregroundStyle(.secondary)
        if review.rows.isEmpty {
          ContentUnavailableView("Review complete", systemImage: "checkmark.circle.fill", description: Text(
            "All captured \(provider.rawValue) reservations have been imported or dismissed. Reload the provider page to check for new reservations."))
        }
        ForEach(groups.keys.sorted(by: >), id: \.self) { month in
          SettingsUI.Section(month.formatted(.dateTime.month(.wide).year())) {
            ForEach(groups[month] ?? []) { booking in
              card(booking)
            }
          }
        }
      }.padding(.vertical, 5)
    }.disabled(busy)
  }

  private func card(_ booking: ProviderBooking) -> some View {
    SettingsUI.Card {
      SettingsUI.Row(title: booking.restaurantName,
                     detail: booking.date.formatted(date: .abbreviated, time: .shortened),
                     symbol: "fork.knife", color: provider.brandColor)
      if let address = booking.address { Label(address, systemImage: "mappin").font(.caption) }
      if let match = booking.match {
        let title = [match.name, match.award].filter { !$0.isEmpty }.joined(separator: " · ")
        Label("Michelin: " + title, systemImage: "star.fill").foregroundStyle(.red).font(.caption)
      }
      HStack {
        Text(provider.rawValue)
        if let seats = booking.partySize { Label("Party of \(seats)", systemImage: "person.2") }
      }.font(.caption).foregroundStyle(.secondary)
      if !booking.located { Text("Location unavailable").font(.caption).foregroundStyle(.secondary) }
      HStack {
        SettingsUI.Action(title: "Dismiss", symbol: "xmark.circle", color: .gray) {
          apply([booking], action: .dismissed)
        }
        SettingsUI.Action(title: "Approve", symbol: "plus.circle.fill", prominent: true) {
          apply([booking], action: .approved)
        }
      }
    }
  }

  private func run(automatic browser: ReservationBrowser? = nil, _ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    operation = Task {
      defer { operation = nil }
      do { try await store.withDataOperation(action) } catch {
        guard !Task.isCancelled else { return }
        if let browser { screen = .account(browser, failure: error.localizedDescription) }
        else { self.error = error.localizedDescription }
      }
    }
  }

  private func fetch(_ browser: ReservationBrowser, automatic: Bool = false) {
    run(automatic: automatic ? browser : nil) {
      screen = .account(browser)
      let rows = try await browser.read()
      var review = try await ReservationHistory.review(rows, in: store.database, guide: guide)
      try Task.checkCancellation()
      try await ReservationImport.saveReview(review.rows, provider: provider, database: store.database)
      try Task.checkCancellation()
      review.invalid += browser.unreadableCount
      let count = review.rows.count
      screen = .review(review, total: count, message: "\(count) to review from \(rows.count) past reservations.")
    }
  }

  private func apply(_ rows: [ProviderBooking], action: ReservationImport.Action) {
    guard case .review(var pending, let total, _) = screen else { return }
    run {
      let missing = rows.filter { !$0.located }
      var candidates = rows
      if action == .approved && !missing.isEmpty {
        let retry = try await ReservationHistory.review(missing, in: store.database, guide: guide)
        let resolved = Dictionary(uniqueKeysWithValues: retry.rows.map { ($0.sourceEventId, $0) })
        candidates = rows.map { resolved[$0.sourceEventId] ?? $0 }
      }
      let done = try await ReservationImport.apply(candidates, provider: provider, action: action, database: store.database)
      if !done.isEmpty { store.changed() }
      pending.rows.removeAll { done.contains($0.id) }
      let unavailable = candidates.count { !$0.located && !done.contains($0.id) }
      var message = action == .dismissed ? "Dismissed \(done.count)." : "Processed \(done.count) reservations."
      if action == .approved && unavailable > 0 {
        message = "\(done.count) processed. Location unavailable for \(unavailable). Try approving again later."
      }
      screen = .review(pending, total: total, message: message)
    }
  }
}
