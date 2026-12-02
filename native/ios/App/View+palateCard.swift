import SwiftUI

extension View {
  func palateCard() -> some View {
    background(PalateStyle.card).clipShape(.rect(cornerRadius: 16))
  }
}
