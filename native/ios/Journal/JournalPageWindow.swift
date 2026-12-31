import Observation

/// The screen owns the requested range. Recycling a row can ask for another page,
/// but cannot cancel the read or race an older filter's results into the list.
@MainActor @Observable final class JournalPageWindow<Filter: Equatable & Sendable> {
  struct Request: Equatable, Sendable {
    let filter: Filter
    let revision: Int
    var count = 64
  }

  private var requested: Request?
  @ObservationIgnored private var generation = 0
  private(set) var displayed: Request?
  private(set) var failed: Request?

  func request(filter: Filter, revision: Int) -> Request {
    var key = Request(filter: filter, revision: revision)
    if let requested, filter == requested.filter { key.count = requested.count }
    return key
  }

  // Checking for an error on a healthy list must not subscribe it to the requested count.
  func hasFailed(_ key: @autoclosure () -> Request) -> Bool {
    guard let failed else { return false }
    return failed == key()
  }

  func isAppend(_ key: Request) -> Bool {
    guard let displayed else { return false }
    return displayed.filter == key.filter && displayed.revision == key.revision
      && key.count > displayed.count
  }

  func advance(near index: Int, loadedCount: Int, request: Request) {
    guard index >= loadedCount - 8, displayed == request, failed != request,
      request == self.request(filter: request.filter, revision: request.revision)
    else { return }
    requested = Request(filter: request.filter, revision: request.revision, count: loadedCount + 64)
  }

  func load<Page>(
    _ key: Request, current: @autoclosure () -> Request, refresh: Bool = false,
    read: @MainActor (_ append: Bool) async throws -> Page,
    apply: (_ page: Page, _ append: Bool) -> Void
  ) async {
    guard !Task.isCancelled, key == current(), let token = begin(key, refresh: refresh) else { return }
    let append = !refresh && isAppend(key)
    func stillCurrent() -> Bool { !Task.isCancelled && accepts(token) && key == current() }
    do {
      let page = try await read(append)
      guard stillCurrent() else { return }
      succeed(key)
      apply(page, append)
    } catch {
      if stillCurrent() { fail(key) }
    }
  }

  func begin(_ key: Request, refresh: Bool = false) -> Int? {
    guard refresh || displayed != key else { return nil }
    requested = key
    failed = nil
    generation &+= 1
    return generation
  }

  func accepts(_ token: Int) -> Bool { generation == token }

  func succeed(_ key: Request) {
    requested = key
    displayed = key
    failed = nil
  }

  func fail(_ key: Request) { failed = key }
}
