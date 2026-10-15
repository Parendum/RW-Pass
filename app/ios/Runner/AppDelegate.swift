import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  // A retained engine allows UIKit scenes to create their own window on iOS27+.
  let rwEngine = FlutterEngine(name: "wang.ruiz.rwpass")
  private var platformBridge: PlatformBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    rwEngine.run()
    GeneratedPluginRegistrant.register(with: rwEngine)
    platformBridge = PlatformBridge(messenger: rwEngine.binaryMessenger)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
