import SwiftUI

enum SettingsUI {
  static let background = Color.black
  static let surface = PalateStyle.card
  static let secondary = PalateStyle.secondaryText
  static let violet = Color(red: 0.55, green: 0.36, blue: 0.96)
  static let purple = Color(red: 0.66, green: 0.33, blue: 0.97)
  static let amber = Color(red: 0.96, green: 0.62, blue: 0.04)
  static let resy = Color(red: 1, green: 0.27, blue: 0.18)
  static let ink = Color(red: 0.07, green: 0.09, blue: 0.15)
  static let openTable = Color(red: 0.85, green: 0.22, blue: 0.26)

  struct Page<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: () -> Content
    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: spacing, content: content)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 32)
      }
      .scrollDismissesKeyboard(.interactively).background(SettingsUI.background)
    }
  }

  struct Heading: View {
    let title, subtitle: String
    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
        Text(subtitle).font(.body).foregroundStyle(secondary).frame(
          minHeight: 24, alignment: .leading)
      }
    }
  }

  struct Section<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
      self.title = title
      self.content = content
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text(title.uppercased()).font(.footnote.weight(.semibold)).tracking(0.4)
          .foregroundStyle(.secondary).padding(.leading, 4).accessibilityAddTraits(.isHeader)
        content()
      }
    }
  }

  struct Card<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
      VStack(alignment: .leading, spacing: 14, content: content)
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(surface, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 5)
    }
  }

  struct Row: View {
    let title, detail, symbol: String
    let color: Color
    var disclosure: String? = nil
    var body: some View {
      HStack(spacing: 12) {
        Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(color)
          .frame(width: 40, height: 40).background(color.opacity(0.15), in: .circle)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
          if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if let disclosure {
          Image(systemName: disclosure).font(.subheadline.weight(.semibold)).foregroundStyle(
            .secondary
          )
          .accessibilityHidden(true)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect).accessibilityElement(children: .combine)
    }
  }

  struct Destination<Content: View>: View {
    let title, detail, symbol: String
    let color: Color
    @ViewBuilder let destination: () -> Content
    var body: some View {
      NavigationLink {
        destination().toolbar(.hidden, for: .tabBar)
      } label: {
        Card {
          Row(
            title: title, detail: detail, symbol: symbol, color: color, disclosure: "chevron.right")
        }
      }.buttonStyle(.plain)
    }
  }

  struct Action: View {
    let title: String
    var symbol: String? = nil
    var color: Color = .blue
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
      Button(action: action) {
        HStack {
          if let symbol { Image(systemName: symbol).foregroundStyle(prominent ? .white : color) }
          Text(title).font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44)
        .foregroundStyle(prominent ? .white : .primary)
        .background(prominent ? color : PalateStyle.surface, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
      }.buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
    }
  }
}
