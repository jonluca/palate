import SwiftUI

/// Lays out date choices and facility tags in reading order at the available width.
struct PalateWrapLayout: Layout {
  var spacing: CGFloat = 8

  private func arrange(_ subviews: Subviews, width: CGFloat) -> ([CGPoint], CGSize) {
    var positions: [CGPoint] = []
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
      positions.append(CGPoint(x: x, y: y))
      used = max(used, x + size.width)
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return (positions, CGSize(width: used, height: y + rowHeight))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = arrange(subviews, width: proposal.width ?? .infinity).1
    return CGSize(width: proposal.width ?? size.width, height: size.height)
  }
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (item, point) in zip(subviews, arrange(subviews, width: bounds.width).0) {
      item.place(
        at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), anchor: .topLeading,
        proposal: .unspecified)
    }
  }
}
