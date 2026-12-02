import SwiftUI
import WebKit

struct ReservationWebView: UIViewRepresentable {
  let browser: ReservationBrowser
  func makeUIView(context: Context) -> WKWebView { browser.webView }
  func updateUIView(_ webView: WKWebView, context: Context) {}
}
