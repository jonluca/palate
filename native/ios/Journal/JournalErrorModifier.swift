import SwiftUI

struct JournalErrorModifier: ViewModifier {
  @Binding var message: String?
  func body(content: Content) -> some View {
    content.alert(
      "Palate", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(message ?? "")
    }
  }
}
