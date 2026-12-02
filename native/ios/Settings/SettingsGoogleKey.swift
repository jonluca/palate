import SwiftUI

struct SettingsGoogleKey: View {
  @AppStorage("googleMapsApiKey") private var saved = ""
  @State private var draft = ""
  @State private var visible = false
  @State private var notice: String?
  private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
  var body: some View {
    SettingsUI.Card {
      HStack {
        SettingsUI.Row(
          title: "Google Maps API Key", detail: "Optional: use your own key for place suggestions",
          symbol: "map.fill", color: .green)
        if !saved.isEmpty { Text("Active").font(.caption2.weight(.medium)).foregroundStyle(.green) }
      }
      HStack {
        Group {
          if visible {
            TextField("Enter your API key", text: $draft)
          } else {
            SecureField("Enter your API key", text: $draft)
          }
        }.textInputAutocapitalization(.never).autocorrectionDisabled().padding(12)
        Button {
          visible.toggle()
        } label: {
          Image(systemName: visible ? "eye.slash.fill" : "eye.fill").padding(12)
        }.accessibilityLabel(visible ? "Hide API key" : "Show API key")
      }.background(SettingsUI.background, in: .rect(cornerRadius: 12))
      SettingsUI.Action(title: trimmed.isEmpty ? "Remove API Key" : "Save API Key") {
        saved = trimmed
        notice = trimmed.isEmpty ? "Google Maps API key removed" : "Google Maps API key saved"
      }.disabled(trimmed == saved)
      Link(destination: URL(string: "https://console.cloud.google.com/apis/credentials")!) {
        Label("Create or manage a key in Google Cloud", systemImage: "questionmark.circle").font(
          .caption)
      }
      if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
    }.onAppear { draft = saved }.onChange(of: saved) { _, key in draft = key }
  }
}
