import SwiftUI

extension Binding {
  /// Dismissing an alert clears the value that supplied its content.
  func isPresent<Item: Sendable>() -> Binding<Bool> where Value == Item? {
    Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
  }
}
