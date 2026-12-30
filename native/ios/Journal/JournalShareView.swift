import SwiftUI

struct JournalShareView<Item>: UIViewControllerRepresentable {
  let item: Item
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [item], applicationActivities: nil)
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
