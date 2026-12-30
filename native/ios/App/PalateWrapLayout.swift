import SwiftUI

/// Wrap tags in reading order. Measure and place with the same line breaks.
struct PalateWrapLayout: Layout {
  var spacing: CGFloat = 8
  var fillWidth = true

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
  }

  private func arrange(_ subviews: Subviews, width: CGFloat, origin: CGPoint? = nil) -> CGSize {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var used: CGFloat = 0
    for item in subviews {
      let size = item.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      if let origin {
        item.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading, proposal: .unspecified)
      }
      used = max(used, x + size.width)
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return CGSize(width: fillWidth && width.isFinite ? width : used, height: y + rowHeight)
  }
}
