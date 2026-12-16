import SwiftUI

private struct ReviewNotice: Identifiable {
  let id = UUID()
  let text: String
  let confirm: Bool?
  let visit: JournalVisit?
  let stamp: Int?
}

struct JournalReviewView: View {
  @Environment(PalateStore.self) private var store
  @Environment(JournalToastCenter.self) private var toasts
  @Environment(ReviewFeedback.self) private var feedback
  @Environment(PhotoScanCoordinator.self) private var scanner
  @AppStorage("reviewFoodFilter") private var food = "on"
  @AppStorage("reviewRestaurantMatchesFilter") private var match = "on"
  @AppStorage("reviewFiltersCollapsed") private var collapsed = true
  @AppStorage("hideUndoBar") private var hideUndo = false
  @AppStorage("fastAnimations") private var fast = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private typealias Pages = JournalPageWindow<JournalReviewQueue.Filter>
  @State private var pages = Pages()
  @State private var queue: JournalReviewQueue?
  @State private var rows: [JournalReviewRow] = []
  @State private var loadedKeys = 0
  @State private var ahead = JournalPreviewWindow()
  private var exactCount: Int { queue?.exactCount ?? 0 }
  private var manifest: JournalReviewManifest? { queue?.manifest }
  @State private var approvalTargets: [JournalReviewManifest.Entry]?
  @State private var pending = false
  @State private var rowActions = [String: Bool]()
  @State private var error: String?
  @State private var visitDetail: JournalReviewRoute?
  @State private var restaurantDetail: String?
  @State private var searchVisit: JournalReviewRow?
  @State private var scrollTarget: String?
  private var currentFilter: JournalReviewQueue.Filter {
    .init(food: food == "on", restaurant: match == "on")
  }
  private var request: Pages.Request {
    pages.request(filter: currentFilter, revision: store.revision)
  }
  private var displayedFilter: JournalReviewQueue.Filter {
    pages.displayed?.filter ?? currentFilter
  }
  private var activeFilters: Int { displayedFilter.activeCount }
  private var placeholder: Bool { !loadFailed && displayedFilter != currentFilter }
  private var more: Bool { loadedKeys < (queue?.keys.count ?? 0) }
  private var pageFailed: Bool { pages.hasFailed(request) && pages.isAppend(request) }
  private var loadFailed: Bool { pages.hasFailed(request) && !pageFailed }

  private var summary: String {
    if manifest == nil {
      return loadFailed ? "Your review queue could not be loaded" : "Loading visits…"
    }
    if manifest?.entries.isEmpty == true { return "No visits pending review" }
    let count = max(0, (queue?.keys.count ?? 0) - exactCount)
    let manual = "\(count.formatted()) \(count == 1 ? "visit needs" : "visits need") manual review"
    guard exactCount > 0 else { return manual }
    return "\(exactCount.formatted()) exact \(exactCount == 1 ? "match" : "matches") shown first"
      + (count > 0 ? ", " + manual : "")
  }

  var body: some View {
    ScrollViewReader { proxy in
      List {
        header { proxy.scrollTo("review.header", anchor: .top) }
          .id("review.header").listRowInsets(.init(top: 0, leading: 16, bottom: 12, trailing: 16))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
        ForEach(JournalIndexedRows(values: rows)) { item in
          let visit = item.value.visit
          JournalReviewCard(
            row: item.value,
            searchMaps: queue?.eligibleMaps.contains(visit.id) == true,
            loadingAction: rowActions[visit.id],
            motion: ReviewMotion(fast: fast, reduceMotion: reduceMotion),
            visible: { size in
              ahead.update(rows: rows, at: item.index, size: size, preview: \.preview)
            }, openVisit: { visitDetail = JournalReviewRoute(visit.id) },
            openPhoto: { visitDetail = JournalReviewRoute(visit.id, asset: $0) },
            openRestaurant: { restaurantDetail = $0 },
            find: { searchVisit = item.value },
            apply: { confirm, place, swipe in
              update(visit, confirm: confirm, place: place, swipe: swipe)
            }
          ).onAppear { requestNextPage(near: item.index) }
            .disabled(pending || placeholder)
            .journalListCard()
        }
        if pages.hasFailed(request) && more {
          Button("Try again") { Task { await load(request, refresh: !pageFailed) } }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else if more {
          ProgressView().frame(maxWidth: .infinity)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .task(id: pages.displayed) { requestNextPage(near: loadedKeys) }
        } else if rows.isEmpty {
          empty.listRowInsets(.init(top: 0, leading: 16, bottom: 12, trailing: 16))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
      }.listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .onChange(of: exactCount) { previous, current in
          if previous > 0 && current == 0 {
            withAnimation(fast || reduceMotion ? nil : .default) {
              proxy.scrollTo("review.header", anchor: .top)
            }
          }
        }
        .onChange(of: scrollTarget) { _, id in
          if let id {
            withAnimation(fast || reduceMotion ? nil : .default) {
              proxy.scrollTo(id, anchor: .init(x: 0.5, y: 0.3))
            }
            scrollTarget = nil
          }
        }
    }
    .safeAreaInset(edge: .top, spacing: 0) { PhotoRefreshIndicator() }
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(item: $visitDetail) {
      JournalVisitView(id: $0.id, initialAssetID: $0.asset).toolbar(.hidden, for: .tabBar)
    }
    .navigationDestination(item: $restaurantDetail) {
      JournalRestaurantView(id: $0).toolbar(.hidden, for: .tabBar)
    }
    .sheet(item: $searchVisit) { row in
      let visit = row.visit
      JournalPlacePicker(
        latitude: visit.latitude, longitude: visit.longitude, calendarTitle: visit.event,
        suggested: row.guide
      ) { place in
        searchVisit = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        update(visit, confirm: true, place: place)
      }
    }
    .modifier(PhotoPreheatWindow(window: ahead, scope: "journal.review"))
    .modifier(JournalPageTask(request: { request }) { await load($0) })
    .refreshable { await retry() }
    .alert(
      "Approve All Exact Matches",
      isPresented: Binding(
        get: { approvalTargets != nil }, set: { if !$0 { approvalTargets = nil } }),
      presenting: approvalTargets
    ) { records in
      Button("Cancel", role: .cancel) {}
      Button("Approve All") {
        run(
          message:
            "Confirmed \(records.count.formatted()) \(records.count == 1 ? "visit" : "visits").",
          removing: Set(records.map(\.id))
        ) {
          try JournalReviewManifest.approve($0, records: records)
        }
      }
    } message: { records in
      Text(
        "This will confirm \(records.count.formatted()) \(records.count == 1 ? "visit" : "visits") where the calendar event name matches a Michelin restaurant."
      )
    }
    .modifier(JournalErrorModifier(message: $error))
  }

  private func header(scroll: @escaping () -> Void) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Review Visits").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
        Text(summary).font(.footnote).foregroundStyle(PalateStyle.secondaryText)
      }
      if exactCount > 1 {
        Button {
          approvalTargets = manifest?.exact
        } label: {
          Label(
            "Approve All Exact Matches (\(exactCount.formatted()))",
            systemImage: "checkmark.circle.fill"
          )
          .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
          .frame(maxWidth: .infinity, minHeight: 44).background(
            Color.green, in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(pending || !rowActions.isEmpty || placeholder)
      }
      if let manifest, manifest.entries.count > exactCount {
        VStack(alignment: .leading, spacing: 0) {
          Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(fast || reduceMotion ? nil : .easeInOut(duration: 0.2)) {
              collapsed.toggle()
            }
          } label: {
            HStack {
              Label(
                activeFilters > 0 ? "Filters (\(activeFilters))" : "Filters",
                systemImage: "line.3.horizontal.decrease")
              Spacer()
              Image(systemName: collapsed ? "chevron.down" : "chevron.up")
            }.font(.footnote).foregroundStyle(PalateStyle.muted).frame(minHeight: 44).contentShape(
              .rect)
          }.buttonStyle(.plain).accessibilityLabel("Review filters").accessibilityValue(
            collapsed ? "Collapsed" : "Expanded")
          if !collapsed {
            HStack(spacing: 8) {
              chip(
                "Food", on: displayedFilter.food
              ) {
                scroll()
                food = food == "on" ? "off" : "on"
              }
              chip(
                "Restaurant Match",
                on: displayedFilter.restaurant
              ) {
                scroll()
                match = match == "on" ? "off" : "on"
              }
            }.padding(.bottom, 12).disabled(placeholder)
          }
        }.padding(.horizontal, 12).palateCard()
      }
      if loadFailed && !rows.isEmpty {
        Button("Try again to load your review queue") { Task { await retry() } }
          .font(.footnote)
      } else if placeholder {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Updating filters…").font(.footnote).foregroundStyle(PalateStyle.secondaryText)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func chip(_ label: String, on: Bool, toggle: @escaping () -> Void) -> some View {
    Button {
      UISelectionFeedbackGenerator().selectionChanged()
      toggle()
    } label: {
      Text(label).font(.footnote.weight(.semibold)).padding(.horizontal, 12).frame(minHeight: 44)
        .foregroundStyle(on ? PalateStyle.blue : PalateStyle.secondaryText)
        .background(on ? PalateStyle.blue.opacity(0.15) : PalateStyle.surface, in: .capsule)
        .overlay {
          Capsule().strokeBorder(on ? PalateStyle.blue.opacity(0.25) : PalateStyle.border)
        }
    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
  }

  @ViewBuilder private var empty: some View {
    if loadFailed {
      VStack(alignment: .leading, spacing: 12) {
        Text("Couldn’t load visits").font(.title3.weight(.semibold))
        Text("Try again to load your review queue.").foregroundStyle(PalateStyle.secondaryText)
        Button("Try again") { Task { await retry() } }.buttonStyle(.borderedProminent)
      }
    } else if manifest == nil || placeholder {
      JournalVisitSkeletonCards()
    } else if manifest?.entries.isEmpty == true {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            .frame(width: 40, height: 40).background(
              .green.opacity(0.15), in: .rect(cornerRadius: 12))
          VStack(alignment: .leading, spacing: 4) {
            Text("Review complete").font(.headline)
            Text("No more visits to review right now.").font(.footnote).foregroundStyle(
              PalateStyle.secondaryText)
          }
        }
        NavigationLink {
          PhotoScanView().toolbar(.hidden, for: .tabBar)
        } label: {
          Text("Scan for new photos").font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48).background(
              PalateStyle.blue, in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(scanner.isWorking)
      }.padding(20).palateCard()
    } else {
      VStack(alignment: .leading, spacing: 12) {
        Text("No visits match these filters").font(.title3.weight(.semibold))
        Text("Clear the filters to see all visits waiting for review.").foregroundStyle(
          PalateStyle.secondaryText)
        if activeFilters > 0 {
          Button("Clear filters") {
            food = "off"
            match = "off"
          }.buttonStyle(.borderedProminent)
        }
      }
    }
  }

  private func update(
    _ v: JournalVisit, confirm: Bool, place: JournalPlace?, swipe: ReviewSwipeState? = nil
  ) {
    guard !confirm || place != nil else {
      swipe?.restore()
      return
    }
    run(
      undoVisit: v, message: place.map { "Confirmed \($0.name)" } ?? "Visit skipped",
      confirm: confirm, removing: [v.id], event: confirm ? "visit_confirmed" : "visit_rejected",
      swipe: swipe
    ) {
      db in
      if confirm, let place {
        try JournalWrite.confirm(db, visitID: v.id, date: v.start, place: place)
      } else {
        try db.execute(
          "UPDATE visits SET status='rejected',updatedAt=? WHERE id=? AND status='pending'",
          [JournalWrite.now, .text(v.id)])
      }
      guard try db.rows("SELECT changes() n").first?.int("n") == 1 else {
        throw StorageError("This visit has already been reviewed.")
      }
    }
  }
  private func run(
    undoVisit: JournalVisit? = nil, message: String = "", confirm: Bool? = nil,
    removing: Set<String> = [], event: String? = nil, swipe: ReviewSwipeState? = nil,
    _ body: @escaping @Sendable (SQLiteConnection) throws -> Void
  ) {
    guard !pending else {
      swipe?.restore()
      return
    }
    if let id = undoVisit?.id, let confirm {
      guard rowActions[id] == nil else {
        swipe?.restore()
        return
      }
      rowActions[id] = confirm
    } else {
      guard rowActions.isEmpty else { return }
      pending = true
    }
    let previous = store.revision
    Task {
      defer {
        if let id = undoVisit?.id { rowActions.removeValue(forKey: id) } else { pending = false }
      }
      do {
        // Save during the exit. Keep the card displaced until both have finished.
        async let saved = store.database.write { db -> Int? in
          try body(db)
          guard let undoVisit else { return nil }
          return try db.rows("SELECT updatedAt FROM visits WHERE id=?", [.text(undoVisit.id)])
            .first?.int("updatedAt")
        }
        await swipe?.finishExit()
        let stamp = try await saved
        withAnimation(swipe?.removal) {
          removeReviewed(removing, revision: previous)
        }
        if undoVisit == nil {
          toasts.show(message)
        } else if !hideUndo {
          feedback.notice = ReviewNotice(
            text: message, confirm: confirm ?? true, visit: undoVisit, stamp: stamp)
        }
        if let event { PalateReporting.event(event) }
      } catch {
        swipe?.restore()
        if undoVisit == nil {
          toasts.show("Failed to confirm visits. Please try again.", failed: true)
        } else {
          self.error = error.localizedDescription
        }
      }
    }
  }

  private func removeReviewed(_ removing: Set<String>, revision: Int) {
    let canPatch =
      !removing.isEmpty && store.revision == revision && pages.displayed == request
    store.changed()
    // A refresh or a second save may have invalidated the page. A successful
    // decision still leaves the visible list, even if the next read fails.
    rows.removeAll { removing.contains($0.id) }
    if canPatch, let queue {
      let remaining = queue.manifest.removing(removing)
      self.queue = JournalReviewQueue(
        manifest: remaining, filter: request.filter, restoredID: queue.restoredID)
      loadedKeys -= queue.keys.prefix(loadedKeys).count { removing.contains($0.id) }
      // A large bulk approval can remove the entire loaded range. Let the
      // screen task refill it even when there is no visible row to prefetch.
      if !more || loadedKeys >= 8 {
        var patched = request
        patched.count = max(64, loadedKeys)
        pages.succeed(patched)
      }
    }
  }

  private func requestNextPage(near index: Int) {
    guard more else { return }
    pages.advance(near: index, loadedCount: loadedKeys, request: request)
  }

  private func retry() async {
    await load(request, refresh: true)
  }

  private func load(_ key: Pages.Request, refresh: Bool = false) async {
    guard !Task.isCancelled, key == request, let token = pages.begin(key, refresh: refresh) else {
      return
    }
    let append = !refresh && pages.isAppend(key)
    let reuse = !refresh && pages.displayed?.revision == key.revision
    let cached = reuse ? queue : nil
    let previous = reuse && !append ? Array(rows.prefix(64)) : []
    let offset = append ? loadedKeys : 0
    let restored = append ? nil : feedback.restoredID
    let keepVisible = restored ?? (pages.displayed?.filter == key.filter ? queue?.restoredID : nil)
    do {
      let (list, page, end) = try await store.database.read { db in
        try Task.checkCancellation()
        let list: JournalReviewQueue
        if append, let cached {
          list = cached
        } else {
          let manifest = try cached?.manifest ?? JournalReviewManifest.load(db)
          list = JournalReviewQueue(manifest: manifest, filter: key.filter, restoredID: keepVisible)
        }
        let restoreIndex = restored.flatMap { id in list.keys.firstIndex { $0.id == id } }
        let end = min(list.keys.count, max(key.count, (restoreIndex ?? -1) + 1))
        let page = try list.page(db, range: offset..<end, previous: previous)
        return (list, page, end)
      }
      try Task.checkCancellation()
      guard pages.accepts(token), key == request else { return }
      loadedKeys = end
      if append {
        rows += page
      } else {
        queue = list
        rows = page
      }
      var displayed = key
      displayed.count = max(key.count, end)
      pages.succeed(displayed)
      if let restored, feedback.restoredID == restored {
        feedback.restoredID = nil
        if page.contains(where: { $0.id == restored }) { scrollTarget = restored }
      }
    } catch {
      guard !Task.isCancelled, pages.accepts(token), key == request else { return }
      pages.fail(key)
    }
  }
}

@MainActor @Observable private final class ReviewFeedback {
  var notice: ReviewNotice?
  var restoredID: String?
  var visibleRoots = Set<UUID>()
}

struct JournalTabRootVisibility: ViewModifier {
  @Environment(ReviewFeedback.self) private var feedback
  @State private var id = UUID()
  func body(content: Content) -> some View {
    content
      .onAppear { feedback.visibleRoots.insert(id) }
      .onDisappear { feedback.visibleRoots.remove(id) }
  }
}

@MainActor @Observable final class JournalToastCenter {
  struct Message: Identifiable {
    let id = UUID()
    let text: String
    let failed: Bool
  }
  private(set) var message: Message?
  func show(_ text: String, failed: Bool = false) {
    UINotificationFeedbackGenerator().notificationOccurred(failed ? .error : .success)
    message = Message(text: text, failed: failed)
  }
  func dismiss() { message = nil }
}

/// The scene owns the action so switching tabs or pushing a detail preserves the five-second undo.
struct JournalReviewFeedbackOverlay: ViewModifier {
  @Environment(PalateStore.self) private var store
  @State private var feedback = ReviewFeedback()
  @State private var toasts = JournalToastCenter()
  @State private var error: String?
  @AppStorage("hideUndoBar") private var hidden = false

  func body(content: Content) -> some View {
    content.environment(feedback).environment(toasts)
      .overlay(alignment: .top) {
        if let message = toasts.message {
          Label(
            message.text,
            systemImage: message.failed ? "xmark.circle.fill" : "checkmark.circle.fill"
          )
          .font(.subheadline.weight(.semibold)).padding(.vertical, 10).padding(.horizontal, 16)
          .background(.regularMaterial, in: .capsule).shadow(radius: 4).padding(.top, 8)
          .allowsHitTesting(false)
        }
      }
      .task(id: toasts.message?.id) {
        guard toasts.message != nil else { return }
        do {
          try await Task.sleep(for: .seconds(3))
          toasts.dismiss()
        } catch {}
      }
      .overlay(alignment: .bottom) {
        if let notice = feedback.notice {
          ReviewNoticeBanner(notice: notice, dismiss: { feedback.notice = nil }) {
            restore(notice)
          }.padding(.bottom, feedback.visibleRoots.isEmpty ? 0 : 57).id(notice.id)
        }
      }
      .task(id: feedback.notice?.id) {
        guard feedback.notice != nil else { return }
        do {
          try await Task.sleep(for: .seconds(5))
          feedback.notice = nil
        } catch {}
      }
      .onChange(of: hidden) { _, value in
        if value && feedback.notice?.visit != nil { feedback.notice = nil }
      }
      .modifier(JournalErrorModifier(message: $error))
  }

  private func restore(_ notice: ReviewNotice) {
    guard feedback.notice?.id == notice.id, let visit = notice.visit, let stamp = notice.stamp
    else { return }
    feedback.notice = nil
    Task {
      do {
        try await store.database.write { db in
          try db.execute(
            "UPDATE visits SET status='pending',updatedAt=? WHERE id=? AND updatedAt=?",
            [JournalWrite.now, .text(visit.id), .integer(Int64(stamp))])
          guard try db.rows("SELECT changes() n").first?.int("n") == 1 else {
            throw StorageError("This visit has changed since the review action.")
          }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        feedback.restoredID = visit.id
        store.changed()
      } catch { self.error = error.localizedDescription }
    }
  }
}

private struct ReviewNoticeBanner: View {
  let notice: ReviewNotice
  let dismiss: () -> Void
  let undo: () -> Void
  @State private var progress: CGFloat = 1
  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { bounds in
        Rectangle().fill(PalateStyle.blue.opacity(0.4)).frame(width: bounds.size.width * progress)
      }
      .frame(height: 3)
      HStack(spacing: 10) {
        let confirm = notice.confirm == true
        Image(systemName: confirm ? "checkmark.circle.fill" : "xmark.circle.fill")
          .foregroundStyle(confirm ? Color.green : .red)
        Text(notice.text).font(.subheadline).lineLimit(2)
        Spacer(minLength: 0)
        if notice.visit != nil {
          Button("Undo", action: undo).font(.subheadline.bold()).buttonStyle(.borderedProminent)
            .tint(PalateStyle.blue)
        }
      }.padding(.horizontal, 16).padding(.vertical, 10)
    }.palateCard().shadow(radius: 8).padding(12).id(notice.id)
      .accessibilityAction(named: "Dismiss", dismiss)
      .gesture(
        DragGesture(minimumDistance: 12).onEnded { if $0.translation.height > 28 { dismiss() } }
      )
      .onChange(of: notice.id, initial: true) { _, _ in
        progress = 1
        withAnimation(.linear(duration: 5)) { progress = 0 }
      }
  }
}

struct JournalVisitSkeletonCards: View {
  var count = 3
  var body: some View {
    VStack(spacing: 16) {
      ForEach(0..<count, id: \.self) { _ in
        VStack(spacing: 0) {
          Rectangle().fill(PalateStyle.surface).frame(height: 112)
          VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 8) {
                bar(18, fraction: 0.6)
                bar(14, fraction: 0.4)
              }
              Capsule().fill(PalateStyle.surface).frame(width: 70, height: 20)
            }
            HStack {
              bar(14, fraction: 0.3)
              Spacer()
              ForEach(0..<2, id: \.self) { _ in
                Circle().fill(PalateStyle.surface).frame(width: 36, height: 36)
              }
            }
          }.padding(16)
        }.palateCard()
      }
    }.accessibilityElement(children: .ignore).accessibilityLabel("Loading visits")
  }

  private func bar(_ height: CGFloat, fraction: CGFloat) -> some View {
    GeometryReader { proxy in
      RoundedRectangle(cornerRadius: 4).fill(PalateStyle.surface).frame(
        width: proxy.size.width * fraction)
    }.frame(height: height)
  }
}
