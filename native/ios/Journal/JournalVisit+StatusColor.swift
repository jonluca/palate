import SwiftUI

extension JournalVisit.Status {
  var color: Color {
    switch self {
    case .pending: .orange
    case .confirmed: .green
    case .rejected: .red
    }
  }
}
