import SwiftUI

struct JournalReviewView: View {
  @Environment(PalateStore.self) private var store
  @Environment(JournalToastCenter.self) private var feedback
  @Environment(PhotoScanCoordinator.self) private var scanner
  private enum FilterSetting: String { case on, off }
  @AppStorage("reviewFoodFilter") private var food = FilterSetting.on
  @AppStorage("reviewRestaurantMatchesFilter") private var match = FilterSetting.on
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
  @State private var approvingAll = false
  @State private var rowActions = [String: JournalVisit.Status]()
  @State private var error: String?
  @State private var detail: JournalReviewCard.Detail?
  @State private var searchVisit: JournalReviewRow?
  @State private var scrollTarget: String?
  private var currentFilter: JournalReviewQueue.Filter {
    .init(food: food == .on, restaurant: match == .on)
  }
  private var request: Pages.Request {
    pages.request(filter: currentFilter, revision: store.revision)
  }
  private var displayedFilter: JournalReviewQueue.Filter {
    pages.displayed?.filter ?? currentFilter
  }
  private var activeFilters: Int { displayedFilter.activeCount }
  private var motion: ReviewMotion { ReviewMotion(fast: fast, reduceMotion: reduceMotion) }
  private var canApproveAll: Bool { !approvingAll && rowActions.isEmpty && !placeholder }
  private var placeholder: Bool { !loadFailed && displayedFilter != currentFilter }
  private var more: Bool { loadedKeys < (queue?.keys.count ?? 0) }
  private var pageFailed: Bool { pages.hasFailed(request) && pages.isAppend(request) }
  private var loadFailed: Bool { pages.hasFailed(request) && !pageFailed }

  private var summary: String {
    guard let queue else {
      return loadFailed ? "Your review queue could not be loaded" : "Loading visits…"
    }
    guard !queue.manifest.entries.isEmpty else { return "No visits pending review" }
    let count = queue.keys.count - exactCount
    let manual = JournalStats.countLabel(count, "visit needs", "visits need") + " manual review"
    guard exactCount > 0 else { return manual }
    let exact = JournalStats.countLabel(exactCount, "exact match", "exact matches") + " shown first"
    return count > 0 ? exact + ", " + manual : exact
  }

  var body: some View {
    ScrollViewReader { proxy in
      List {
        header { proxy.scrollTo("review.header", anchor: .top) }
          .id("review.header").listRowInsets(.init(top: 0, leading: 16, bottom: 12, trailing: 16))
          .listRowSeparator(.hidden).listRowBackground(Color.clear)
        ForEach(JournalIndexedRows(values: rows)) { item in
          let row = item.value
          JournalReviewCard(
            row: row, searchMaps: queue?.eligibleMaps.contains(row.id) == true,
            loadingAction: rowActions[row.id], motion: motion,
            visible: { ahead.update(rows: rows, at: item.index, size: $0, preview: \.preview) },
            open: { detail = $0 }, find: { searchVisit = row },
            apply: { update(row.visit, decision: $0, swipe: $1) }
          )
          .onAppear { requestNextPage(near: item.index) }
          .disabled(approvingAll || placeholder)
          .journalListCard()
        }
        Group {
          if more, pages.hasFailed(request) {
            Button("Try again") { Task { await load(request, refresh: !pageFailed) } }
          } else if more {
            ProgressView().frame(maxWidth: .infinity)
              .task(id: pages.displayed) { requestNextPage(near: loadedKeys) }
          } else if rows.isEmpty {
            empty.listRowInsets(.init(top: 0, leading: 16, bottom: 12, trailing: 16))
          }
        }.listRowBackground(Color.clear).listRowSeparator(.hidden)
      }.listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .onChange(of: exactCount) { previous, current in
          if previous > 0 && current == 0 {
            withAnimation(motion.scroll) {
              proxy.scrollTo("review.header", anchor: .top)
            }
          }
        }
        .onChange(of: scrollTarget) { _, id in
          if let id {
            withAnimation(motion.scroll) {
              proxy.scrollTo(id, anchor: .init(x: 0.5, y: 0.3))
            }
            scrollTarget = nil
          }
        }
    }
    .safeAreaInset(edge: .top, spacing: 0) { PhotoRefreshIndicator() }
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(item: $detail) { destination in
      Group {
        switch destination {
        case .visit(let id, let asset): JournalVisitView(id: id, initialAssetID: asset)
        case .restaurant(let id): JournalRestaurantView(id: id)
        }
      }.toolbar(.hidden, for: .tabBar)
    }
    .sheet(item: $searchVisit) { row in
      let visit = row.visit
      JournalPlacePicker(
        latitude: visit.latitude, longitude: visit.longitude, calendarTitle: visit.event,
        suggested: row.guide
      ) { place in
        searchVisit = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        update(visit, decision: .confirm(place))
      }
    }
    .modifier(PhotoPreheatWindow(window: ahead, scope: "journal.review"))
    .modifier(JournalPageTask(request: { request }) { await load($0) })
    .refreshable { await load(request, refresh: true) }
    .alert(
      "Approve All Exact Matches",
      isPresented: $approvalTargets.isPresent(),
      presenting: approvalTargets
    ) { records in
      Button("Cancel", role: .cancel) {}
      Button("Approve All") { approve(records) }
    } message: { records in
      Text("This will confirm \(JournalStats.visitCount(records.count)) where the calendar event name matches a Michelin restaurant.")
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
        Button { approvalTargets = manifest?.exact } label: {
          Label("Approve All Exact Matches (\(exactCount.formatted()))", systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44).background(.green, in: .rect(cornerRadius: 12))
        }.buttonStyle(.plain).disabled(!canApproveAll)
      }
      if let manifest, manifest.entries.count > exactCount {
        DisclosureGroup(isExpanded: Binding(get: { !collapsed }, set: { collapsed = !$0 })) {
          HStack(spacing: 8) {
            chip("Food", on: displayedFilter.food, setting: $food, scroll: scroll)
            chip("Restaurant Match", on: displayedFilter.restaurant, setting: $match, scroll: scroll)
          }.frame(maxWidth: .infinity, alignment: .leading).disabled(placeholder)
        } label: {
          Label(activeFilters > 0 ? "Filters (\(activeFilters))" : "Filters", systemImage: "line.3.horizontal.decrease")
            .font(.footnote).foregroundStyle(PalateStyle.secondaryText).accessibilityLabel("Review filters")
        }.padding(12).palateCard().sensoryFeedback(.impact(weight: .light), trigger: collapsed)
      }
      if loadFailed && !rows.isEmpty {
        Button("Try again to load your review queue") { Task { await load(request, refresh: true) } }
          .font(.footnote)
      } else if placeholder {
        ProgressView("Updating filters…").controlSize(.small)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func chip(
    _ label: String, on: Bool, setting: Binding<FilterSetting>, scroll: @escaping () -> Void
  ) -> some View {
    PalateFilterButton(title: label, selected: on) {
      scroll()
      setting.wrappedValue = setting.wrappedValue == .on ? .off : .on
    }.sensoryFeedback(.selection, trigger: on)
  }

  @ViewBuilder private var empty: some View {
    if loadFailed {
      VStack(alignment: .leading, spacing: 12) {
        Text("Couldn’t load visits").font(.title3.weight(.semibold))
        Text("Try again to load your review queue.").foregroundStyle(PalateStyle.secondaryText)
        Button("Try again") { Task { await load(request, refresh: true) } }.buttonStyle(.borderedProminent)
      }
    } else if manifest == nil || placeholder {
      ProgressView("Loading visits…").frame(maxWidth: .infinity)
    } else if manifest?.entries.isEmpty == true {
      ContentUnavailableView {
        Label("Review complete", systemImage: "checkmark.circle.fill")
      } description: {
        Text("No more visits to review right now.")
      } actions: {
        NavigationLink("Scan for new photos") { PhotoScanView() }
          .buttonStyle(.borderedProminent).disabled(scanner.isWorking)
      }
    } else {
      ContentUnavailableView {
        Label("No visits match these filters", systemImage: "line.3.horizontal.decrease")
      } actions: {
        Button("Clear filters") {
          food = .off
          match = .off
        }.buttonStyle(.borderedProminent)
      }
    }
  }

  private func approve(_ records: [JournalReviewManifest.Entry]) {
    guard canApproveAll else { return }
    approvingAll = true
    let revision = store.revision
    Task {
      defer { approvingAll = false }
      do {
        try await store.database.write { try JournalReviewManifest.approve($0, records: records) }
        removeReviewed(Set(records.map(\.id)), revision: revision)
        feedback.show("Confirmed \(JournalStats.visitCount(records.count)).")
      } catch {
        feedback.show("Failed to confirm visits. Please try again.", failed: true)
      }
    }
  }

  private func update(
    _ visit: JournalVisit, decision: JournalReviewRow.Decision, swipe: ReviewSwipeState? = nil
  ) {
    guard !approvingAll, rowActions[visit.id] == nil else {
      swipe?.restore()
      return
    }
    rowActions[visit.id] = decision.status
    let revision = store.revision
    Task {
      defer { rowActions[visit.id] = nil }
      do {
        // Keep the card displaced until both the write and the exit animation finish.
        async let saved = store.database.write { try decision.save($0, visit: visit) }
        let removal = await swipe?.finishExit()
        let stamp = try await saved
        withAnimation(removal) { removeReviewed([visit.id], revision: revision) }
        if !hideUndo, let stamp {
          feedback.notice = .init(decision: decision, visitID: visit.id, stamp: stamp)
        }
        PalateReporting.event(decision.status == .confirmed ? .visitConfirmed : .visitRejected)
      } catch {
        swipe?.restore()
        self.error = error.localizedDescription
      }
    }
  }

  private func removeReviewed(_ removing: Set<String>, revision: Int) {
    let canPatch = store.revision == revision && pages.displayed == request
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

  private func load(_ key: Pages.Request, refresh: Bool = false) async {
    await pages.load(key, current: request, refresh: refresh) { append in
      let cached = !refresh && pages.displayed?.revision == key.revision ? queue : nil
      let previous = cached != nil && !append ? Array(rows.prefix(64)) : []
      let offset = append ? loadedKeys : 0
      let restored = append ? nil : feedback.restoredID
      let keepVisible = restored ?? (pages.displayed?.filter == key.filter ? queue?.restoredID : nil)
      return try await store.database.read { db in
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
        return (list, page, end, restored)
      }
    } apply: { result, append in
      let (list, page, end, restored) = result
      loadedKeys = end
      if append {
        rows += page
        return
      }
      queue = list
      rows = page
      if end > key.count {
        pages.succeed(.init(filter: key.filter, revision: key.revision, count: end))
      }
      guard let restored, feedback.restoredID == restored else { return }
      feedback.restoredID = nil
      if page.contains(where: { $0.id == restored }) { scrollTarget = restored }
    }
  }
}

struct JournalTabRootVisibility: ViewModifier {
  @Environment(JournalToastCenter.self) private var feedback
  @State private var id = UUID()
  func body(content: Content) -> some View {
    content
      .onAppear { feedback.visibleRoots.insert(id) }
      .onDisappear { feedback.visibleRoots.remove(id) }
  }
}

@MainActor @Observable final class JournalToastCenter {
  struct Notice: Identifiable {
    let id = UUID()
    let decision: JournalReviewRow.Decision
    let visitID: String
    let stamp: Int
  }
  var notice: Notice?
  var restoredID: String?
  var visibleRoots = Set<UUID>()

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
  @State private var feedback = JournalToastCenter()
  @State private var error: String?
  @AppStorage("hideUndoBar") private var hidden = false

  func body(content: Content) -> some View {
    content.environment(feedback)
      .overlay(alignment: .top) {
        if let message = feedback.message {
          Label(message.text, systemImage: message.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold)).padding(.vertical, 10).padding(.horizontal, 16)
            .background(.regularMaterial, in: .capsule).shadow(radius: 4).padding(.top, 8)
            .allowsHitTesting(false)
            .task(id: message.id) {
              try? await Task.sleep(for: .seconds(3))
              if !Task.isCancelled, feedback.message?.id == message.id { feedback.dismiss() }
            }
        }
      }
      .overlay(alignment: .bottom) {
        if let notice = feedback.notice {
          ReviewNoticeBanner(notice: notice) {
            if feedback.notice?.id == notice.id { feedback.notice = nil }
          } undo: {
            restore(notice)
          }.padding(.bottom, feedback.visibleRoots.isEmpty ? 0 : 57).id(notice.id)
        }
      }
      .onChange(of: hidden) { _, value in
        if value { feedback.notice = nil }
      }
      .modifier(JournalErrorModifier(message: $error))
  }

  private func restore(_ notice: JournalToastCenter.Notice) {
    guard feedback.notice?.id == notice.id else { return }
    feedback.notice = nil
    Task {
      do {
        try await store.database.write { db in
          try db.execute(
            "UPDATE visits SET status='pending',updatedAt=? WHERE id=? AND updatedAt=? AND status=?",
            [JournalWrite.now, .text(notice.visitID), .integer(Int64(notice.stamp)),
             .text(notice.decision.status.rawValue)])
          guard db.changes == 1 else {
            throw StorageError("This visit has changed since the review action.")
          }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        feedback.restoredID = notice.visitID
        store.changed()
      } catch { self.error = error.localizedDescription }
    }
  }
}

private struct ReviewNoticeBanner: View {
  let notice: JournalToastCenter.Notice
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
        Image(systemName: notice.decision.status == .confirmed ? "checkmark.circle.fill" : "xmark.circle.fill")
          .foregroundStyle(notice.decision.status.color)
        Text(notice.decision.message).font(.subheadline).lineLimit(2)
        Spacer(minLength: 0)
        Button("Undo", action: undo).font(.subheadline.bold()).buttonStyle(.borderedProminent)
          .tint(PalateStyle.blue)
      }.padding(.horizontal, 16).padding(.vertical, 10)
    }.palateCard().shadow(radius: 8).padding(12)
      .accessibilityAction(named: "Dismiss", dismiss)
      .gesture(
        DragGesture(minimumDistance: 12).onEnded { if $0.translation.height > 28 { dismiss() } }
      )
      .task {
        withAnimation(.linear(duration: 5)) { progress = 0 }
        try? await Task.sleep(for: .seconds(5))
        if !Task.isCancelled { dismiss() }
      }
  }
}
