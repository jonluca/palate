import UIKit

@main
final class PalateApp: UIResponder, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    _ = PalateReporting.startCrashReporting
    return true
  }

  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
    configuration.delegateClass = PalateScene.self
    return configuration
  }
}

@MainActor final class PalateScene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var session: JournalSession?
  private var opening: Task<Void, Never>?

  func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options: UIScene.ConnectionOptions)
  {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    self.window = window
    window.overrideUserInterfaceStyle = .dark
    window.tintColor = .systemBlue
    window.rootViewController = JournalOpeningController()
    window.makeKeyAndVisible()
    let session = JournalSession(url: options.urlContexts.first?.url)
    self.session = session
    opening = Task {
      await session.prepare()
      guard !Task.isCancelled else { return }
      CATransaction.begin()
      CATransaction.setCompletionBlock {
        Task { @MainActor in
          session.presented = true
          PalateReporting.startAnalytics()
        }
      }
      window.rootViewController = session.journalController()
      CATransaction.commit()
    }
  }

  func sceneDidBecomeActive(_ scene: UIScene) { session?.active = true }
  func sceneWillResignActive(_ scene: UIScene) { session?.active = false }
  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    if let url = contexts.first?.url { session?.receive(url) }
  }
  func sceneDidDisconnect(_ scene: UIScene) { opening?.cancel() }
}

/// UIKit can draw and announce the journal open while SQLite migrates or reads its first page.
private final class JournalOpeningController: UIViewController {
  override func loadView() {
    view = UIView()
    view.backgroundColor = .systemGroupedBackground
    let title = UILabel()
    title.text = "Palate"
    title.font = .preferredFont(forTextStyle: .largeTitle)
    title.adjustsFontForContentSizeCategory = true
    title.accessibilityTraits = .header
    let progress = UIActivityIndicatorView(style: .medium)
    progress.startAnimating()
    let status = UILabel()
    status.text = "Opening your journal…"
    status.font = .preferredFont(forTextStyle: .body)
    status.textColor = .secondaryLabel
    status.adjustsFontForContentSizeCategory = true
    let line = UIStackView(arrangedSubviews: [progress, status])
    line.spacing = 10
    let stack = UIStackView(arrangedSubviews: [title, line])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
    ])
  }
}
