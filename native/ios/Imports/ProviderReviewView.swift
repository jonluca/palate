import SwiftUI

struct ProviderReviewView: View {
  @Environment(PalateStore.self) private var store
  let provider: ReservationProvider
  @State private var browser: ReservationBrowser?
  @State private var bookings: [ProviderBooking]?
  @State private var busy = false
  @State private var message: String?
  @State private var error: String?
  @State private var operation: Task<Void, Never>?

  var body: some View {
    Group {
      if let bookings {
        review(bookings)
      } else if let browser {
        VStack(spacing: 0) {
          ReservationWebView(browser: browser)
          Divider()
          HStack {
            Button {
              browser.webView.goBack()
            } label: {
              Image(systemName: "chevron.backward")
            }
            .accessibilityLabel("Back in browser")
            Spacer()
            if busy { ProgressView().padding(.trailing, 4) }
            Button(busy ? "Reading history…" : "Read past reservations") { fetch(browser) }
              .buttonStyle(.borderedProminent).disabled(busy || !browser.onProvider)
            Spacer()
            Button {
              browser.webView.load(URLRequest(url: provider.account))
            } label: {
              Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("Reload account").disabled(busy)
          }.padding()
        }
      } else {
        ProgressView()
      }
    }
    .navigationTitle(provider.rawValue).navigationBarTitleDisplayMode(.inline)
    .task {
      guard browser == nil, bookings == nil else { return }
      do {
        let saved = try await ReservationImport.savedReview(
          provider: provider, database: store.database)
        try Task.checkCancellation()
        if !saved.isEmpty {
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

  private func review(_ rows: [ProviderBooking]) -> some View {
    List {
      if let message { Text(message).foregroundStyle(.secondary) }
      if !rows.isEmpty {
        Section {
          Button("Import all \(rows.filter(\.located).count) located reservations") {
            apply(rows.filter(\.located), dismiss: false)
          }
          .disabled(!rows.contains(where: \.located))
        }
        ForEach(rows) { booking in
          VStack(alignment: .leading, spacing: 6) {
            Text(booking.restaurantName).font(.headline)
            Text(booking.date.formatted(date: .abbreviated, time: .shortened))
            if let address = booking.address {
              Text(address).font(.footnote).foregroundStyle(.secondary)
            }
            if let partySize = booking.partySize {
              Label("Party of \(partySize)", systemImage: "person.2").font(.caption)
            }
            if let match = booking.match {
              Label(
                [match.name, match.award].filter { !$0.isEmpty }.joined(separator: " · "),
                systemImage: "star.fill"
              )
              .foregroundStyle(.red).font(.caption)
            }
            if !booking.located {
              Text("Location unavailable").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
              Button("Import") { apply([booking], dismiss: false) }.buttonStyle(.borderedProminent)
                .disabled(!booking.located)
              Button("Dismiss") { apply([booking], dismiss: true) }.buttonStyle(.bordered)
            }.padding(.top, 4)
          }.padding(.vertical, 4)
        }
      } else {
        ContentUnavailableView("No reservations to review", systemImage: "checkmark.circle")
      }
      Button("Return to \(provider.rawValue)") {
        self.bookings = nil
        if browser == nil { browser = ReservationBrowser(provider: provider) }
        message = nil
      }
    }.disabled(busy)
  }

  private func fetch(_ browser: ReservationBrowser) {
    guard !busy else { return }
    busy = true
    operation = Task {
      defer { busy = false }
      do {
        let rows = try await browser.read()
        let found = try await ReservationHistory.review(rows, in: store.database)
        try Task.checkCancellation()
        try await ReservationImport.saveReview(found, provider: provider, database: store.database)
        try Task.checkCancellation()
        bookings = found
        message = "\(found.count) to review from \(rows.count) past reservations."
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }

  private func apply(_ rows: [ProviderBooking], dismiss: Bool) {
    guard !busy else { return }
    busy = true
    operation = Task {
      defer { busy = false }
      do {
        let completed = try await ReservationImport.apply(
          rows, provider: provider, dismiss: dismiss, database: store.database)
        store.changed()
        bookings?.removeAll { completed.contains($0.id) }
        message =
          dismiss ? "Dismissed \(completed.count)." : "Processed \(completed.count) reservations."
      } catch { self.error = error.localizedDescription }
    }
  }
}
