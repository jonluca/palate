import SwiftUI

struct JournalErrorModifier: ViewModifier {
  @Binding var message: String?
  func body(content: Content) -> some View {
    content.alert(
      "Palate", isPresented: $message.isPresent()
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(message ?? "")
    }
  }
}
