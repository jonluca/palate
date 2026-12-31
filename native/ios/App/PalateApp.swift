import UIKit

@main
final class PalateApp: UIResponder, UIApplicationDelegate {
  // A background launch may never connect a scene. Both entry points must
  // share the journal connection, revision counter and scan ownership.
  let store = PalateStore()
  let photos = PhotoScanCoordinator()

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    _ = PalateReporting.startCrashReporting
    BackgroundPhotoTask.register(scanner: photos, store: store)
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
    guard let scene = scene as? UIWindowScene, let app = UIApplication.shared.delegate as? PalateApp else { return }
    let window = UIWindow(windowScene: scene)
    self.window = window
    window.overrideUserInterfaceStyle = .dark
    window.tintColor = .systemBlue
    window.rootViewController = JournalOpeningController()
    window.makeKeyAndVisible()
    let session = JournalSession(url: options.urlContexts.first?.url, store: app.store, photos: app.photos)
    self.session = session
    opening = Task {
      await session.prepare()
      guard !Task.isCancelled else { return }
      window.rootViewController = session.journalController()
    }
  }

  func sceneDidBecomeActive(_ scene: UIScene) { session?.active = true }
  func sceneWillResignActive(_ scene: UIScene) { session?.active = false }
  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    if let url = contexts.first?.url { session?.request = url }
  }
  func sceneDidDisconnect(_ scene: UIScene) {
    opening?.cancel()
    session?.photos.suspendAutomaticRefresh()
  }
}

/// Continue the system launch screen until the journal, onboarding, or recovery screen is ready.
private final class JournalOpeningController: UIViewController {
  override func loadView() {
    let logo = UIImageView(image: UIImage(resource: .splashScreenLogo))
    logo.backgroundColor = UIColor(resource: .splashScreenBackground)
    logo.contentMode = .center
    logo.isAccessibilityElement = false
    view = logo
  }
}
