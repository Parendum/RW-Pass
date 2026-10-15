import Flutter
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var privacyCover: UIView?
  private var app: AppDelegate? {UIApplication.shared.delegate as? AppDelegate}
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene, let app = app else {return}
    let window = UIWindow(windowScene: scene)
    window.rootViewController = FlutterViewController(engine: app.rwEngine, nibName: nil, bundle: nil)
    self.window = window; app.window = window; window.makeKeyAndVisible()
  }
  // Flutter3.32 predates FlutterSceneDelegate; forward scene lifecycle explicitly
  // so Dart's lock-on-background policy also applies with the modern UIKit lifecycle.
  func sceneDidBecomeActive(_ scene: UIScene) {
    privacyCover?.removeFromSuperview(); privacyCover = nil
    app?.rwEngine.lifecycleChannel.sendMessage("AppLifecycleState.resumed")
  }
  func sceneWillResignActive(_ scene: UIScene) {
    // UIKit snapshots the scene before Dart receives its background transition.
    // This cover leaves authentication state unchanged while Face ID is active.
    if privacyCover == nil, let window = window {
      let cover = UIView(frame: window.bounds)
      cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      cover.backgroundColor = .systemBackground
      let label = UILabel(frame: cover.bounds)
      label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      label.text = "RW Pass"; label.textAlignment = .center
      label.font = .preferredFont(forTextStyle: .title1)
      cover.addSubview(label); window.addSubview(cover); privacyCover = cover
    }
    app?.rwEngine.lifecycleChannel.sendMessage("AppLifecycleState.inactive")
  }
  func sceneDidEnterBackground(_ scene: UIScene) {app?.rwEngine.lifecycleChannel.sendMessage("AppLifecycleState.paused")}
  func sceneWillEnterForeground(_ scene: UIScene) {app?.rwEngine.lifecycleChannel.sendMessage("AppLifecycleState.inactive")}
  func sceneDidDisconnect(_ scene: UIScene) {app?.rwEngine.lifecycleChannel.sendMessage("AppLifecycleState.detached")}
}
