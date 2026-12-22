import UIKit
import LocalAuthentication

// Compiled alongside the unmodified production RWKeychain implementation.
// Only for a disposable simulator; never included in the shipping application.
@main final class KeychainProbe: UIResponder, UIApplicationDelegate {
  func application(_ app: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: "QA", sessionRole: session.role)
    configuration.delegateClass = ProbeScene.self
    return configuration
  }
}
final class ProbeScene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene else {return}
    let window = UIWindow(windowScene: scene)
    let view = UIViewController(); view.view.backgroundColor = .systemBackground
    window.rootViewController = view; self.window = window; window.makeKeyAndVisible()
    Task {
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      let context = LAContext(); var error: NSError?
      let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
      print("RW_KEYCHAIN_QA available=\(available) error=\(String(describing: error))")
      do {
        let account = "disposable-simulator-probe"
        try RWKeychain.delete(account)
        try RWKeychain.put(account, data: Data("disposable-keychain-probe-2026".utf8))
        defer { try? RWKeychain.delete(account) }
        print("RW_KEYCHAIN_QA stored using production ACL")
        let value = try await RWKeychain.read(account)
        print("RW_KEYCHAIN_QA readMatches=\(value == Data("disposable-keychain-probe-2026".utf8))")
      } catch {
        print("RW_KEYCHAIN_QA denied=\(error as NSError)")
      }
      fflush(stdout)
    }
  }
}
