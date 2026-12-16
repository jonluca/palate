import Observation

/// The screen owns the requested range. Recycling a row can ask for another page,
/// but cannot cancel the read or race an older filter's results into the list.
@MainActor @Observable final class JournalPageWindow<Filter: Equatable & Sendable> {
  struct Request: Equatable, Sendable {
    let filter: Filter
    let revision: Int
    var count = 64
  }

  private var rangeFilter: Filter?
  private var count = 64
  @ObservationIgnored private var generation = 0
  private(set) var displayed: Request?
  private(set) var failed: Request?

  func request(filter: Filter, revision: Int) -> Request {
    var key = Request(filter: filter, revision: revision)
    if filter == rangeFilter { key.count = count }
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
    rangeFilter = request.filter
    count = loadedCount + 64
  }

  func begin(_ key: Request, refresh: Bool = false) -> Int? {
    guard refresh || displayed != key else { return nil }
    rangeFilter = key.filter
    count = key.count
    failed = nil
    generation &+= 1
    return generation
  }

  func accepts(_ token: Int) -> Bool { generation == token }

  func succeed(_ key: Request) {
    rangeFilter = key.filter
    count = key.count
    displayed = key
    failed = nil
  }

  func fail(_ key: Request) { failed = key }
}
