import Foundation

enum ReservationProvider: String, CaseIterable, Identifiable, Sendable {
  case resy = "Resy"
  case openTable = "OpenTable"
  case tock = "Tock"
  var id: Self { self }
  var source: String { rawValue.lowercased() }

  var account: URL {
    switch self {
    case .resy: URL(string: "https://resy.com/account/reservations")!
    case .openTable: URL(string: "https://www.opentable.com/user/dining-dashboard")!
    case .tock: URL(string: "https://www.exploretock.com/profile/reservations/past")!
    }
  }

  func isAccount(_ url: URL?) -> Bool {
    accepts(url) && url?.path == account.path
  }

  func accepts(_ url: URL?, signIn: Bool = false) -> Bool {
    guard let url, url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443,
      let host = url.host?.lowercased()
    else { return false }
    if !signIn { return host == account.host }
    let domain = String(account.host!.replacingOccurrences(of: "www.", with: ""))
    return host == domain || host.hasSuffix("." + domain)
      || [
        "accounts.google.com", "appleid.apple.com", "www.facebook.com", "americanexpress.com",
        "www.americanexpress.com",
      ].contains(host)
  }
}
