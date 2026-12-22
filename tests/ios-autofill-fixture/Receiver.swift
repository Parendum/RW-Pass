import UIKit

@main final class TestReceiver: UIResponder, UIApplicationDelegate {
  func application(
    _ app: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let c = UISceneConfiguration(name: "QA", sessionRole: session.role)
    c.delegateClass = LoginScene.self
    return c
  }
}
final class LoginScene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  let user = UITextField()
  let password = UITextField()
  let result = UILabel()
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
  ) {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    let vc = UIViewController()
    vc.view.backgroundColor = .systemBackground
    let title = UILabel()
    title.text = "RW Pass • AutoFill QA"
    title.font = .preferredFont(forTextStyle: .title1)
    user.placeholder = "Username"
    user.textContentType = .username
    user.autocapitalizationType = .none
    user.keyboardType = .emailAddress
    password.placeholder = "Password"
    password.isSecureTextEntry = true
    password.textContentType = .password
    for field in [user, password] {
      field.borderStyle = .roundedRect
      field.heightAnchor.constraint(equalToConstant: 48).isActive = true
      field.addTarget(self, action: #selector(check), for: .editingChanged)
    }
    let clear = UIButton(type: .system)
    clear.setTitle("Clear test fields", for: .normal)
    clear.addTarget(self, action: #selector(reset), for: .touchUpInside)
    result.numberOfLines = 0
    check()
    let stack = UIStackView(arrangedSubviews: [title, user, password, result, clear])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    vc.view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor, constant: -24),
      stack.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor, constant: 48),
    ])
    window.rootViewController = vc
    self.window = window
    window.makeKeyAndVisible()
  }
  @objc func reset() {
    user.text = ""
    password.text = ""
    check()
  }
  @objc func check() {
    let ok = user.text == "tester@example.org" && password.text == "RW-QA-Example-Only-42"
    result.text =
      ok
      ? "PASS • Username and password match"
      : ((user.text ?? "").isEmpty && (password.text ?? "").isEmpty
        ? "Empty • no data received" : "Incomplete or different credentials")
    result.textColor = ok ? .systemGreen : .secondaryLabel
  }
}
