import SwiftUI

extension View {
  func journalListCard(bottomSpacing: CGFloat = 16) -> some View {
    listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .listRowInsets(.init(top: 0, leading: 16, bottom: bottomSpacing, trailing: 16))
  }
}
