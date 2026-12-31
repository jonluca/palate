import SwiftUI

struct PalateFilterButton: View {
  let title: String
  let selected: Bool
  var tint = PalateStyle.blue
  let action: () -> Void

  var body: some View {
    Button(title, action: action)
      .font(.footnote.weight(.medium)).buttonStyle(.bordered).buttonBorderShape(.capsule)
      .tint(selected ? tint : PalateStyle.secondaryText).controlSize(.large)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct PalateFilterPills<Option: Hashable>: View {
  let options: [Option]
  @Binding var selection: Option
  let label: (Option) -> String

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(options, id: \.self) { option in
          PalateFilterButton(title: label(option), selected: option == selection) { selection = option }
        }
      }.padding(.vertical, 2)
    }.scrollIndicators(.hidden).sensoryFeedback(.selection, trigger: selection)
  }
}
