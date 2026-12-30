import SwiftUI

struct PalateFilterPills<Option: Hashable>: View {
  let options: [Option]
  @Binding var selection: Option
  var label: (Option) -> String = { String(describing: $0) }

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(options, id: \.self) { option in
          let selected = option == selection
          Button {
            selection = option
          } label: {
            Text(label(option)).font(.footnote.weight(selected ? .semibold : .regular))
              .foregroundStyle(selected ? PalateStyle.blue : Color.white)
              .padding(.horizontal, 14).frame(minHeight: 44)
              .background(
                selected ? PalateStyle.blue.opacity(0.15) : PalateStyle.surface.opacity(0.7),
                in: .capsule
              )
              .overlay {
                Capsule().strokeBorder(
                  selected ? PalateStyle.blue.opacity(0.3) : PalateStyle.border)
              }
          }
          .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        }
      }.padding(.vertical, 2)
    }.scrollIndicators(.hidden).sensoryFeedback(.selection, trigger: selection)
  }
}
