import SwiftUI

struct JournalCardSurface: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(.vertical, 4)
      .listRowSeparator(.hidden)
      .listRowBackground(
        RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .secondarySystemGroupedBackground))
          .padding(.vertical, 4))
  }
}
