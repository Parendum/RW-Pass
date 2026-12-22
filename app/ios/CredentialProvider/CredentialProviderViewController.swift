import AuthenticationServices
import LocalAuthentication
import UIKit

final class CredentialProviderViewController: ASCredentialProviderViewController,
  UITableViewDataSource, UITableViewDelegate
{
  private var entries: [[String: String]] = []
  private let table = UITableView()
  private var authenticated = false
  private var authenticationContext: LAContext?
  private var pendingUnlock: (([[String: String]]) -> Void)?
  private var visible = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    visible = true
    startAuthenticationIfReady()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    visible = false
    resetRequest()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let bar = UINavigationBar()
    let item = UINavigationItem(title: "RW Pass")
    item.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
    bar.items = [item]
    table.dataSource = self
    table.delegate = self
    for component in [bar, table] {
      component.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(component)
    }
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      table.topAnchor.constraint(equalTo: bar.bottomAnchor),
      table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }
  override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    loadViewIfNeeded()
    unlock { [weak self] all in
      guard let self else { return }
      let hosts = serviceIdentifiers.compactMap {
        URL(string: $0.identifier)?.host ?? $0.identifier
      }.map { $0.lowercased() }
      self.entries = all.filter { entry in
        guard !hosts.isEmpty else { return true }
        guard let raw = entry["url"], let host = URL(string: raw)?.host?.lowercased() else {
          return false
        }
        return hosts.contains(host)
      }
      let target = hosts.joined(separator: ", ")
      guard !self.entries.isEmpty else {
        self.showNotice(
          all.isEmpty ? "The published vault is empty." : "No matching credentials for " + target,
          "Check the website address in the published vault. RW Pass matches the exact host.")
        return
      }
      self.setHeader(hosts.isEmpty ? "Choose a credential" : "Choose a credential for " + target)
      self.table.reloadData()
    }
  }

  private func setHeader(_ message: String) {
    view.layoutIfNeeded()
    let width = max(1, table.bounds.width - 40)
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.text = message
    label.textAlignment = .center
    label.numberOfLines = 0
    let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    let header = UIView(frame: CGRect(x: 0, y: 0, width: table.bounds.width, height: size.height + 40))
    label.frame = CGRect(x: 20, y: 20, width: width, height: size.height)
    label.autoresizingMask = [.flexibleWidth]
    header.addSubview(label)
    table.tableHeaderView = header
  }

  // Cancelling a failed lookup dismisses the sheet without an explanation in Safari.
  private func showNotice(_ title: String, _ detail: String) {
    resetRequest()
    table.isUserInteractionEnabled = true
    setHeader(title + "\n\n" + detail)
  }

  override func provideCredentialWithoutUserInteraction(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    cancel(.userInteractionRequired)
  }
  override func prepareInterfaceToProvideCredential(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    unlock { [weak self] entries in
      guard let self else { return }
      let requestedHost =
        (URL(string: credentialIdentity.serviceIdentifier.identifier)?.host
        ?? credentialIdentity.serviceIdentifier.identifier).lowercased()
      guard
        let entry = entries.first(where: {
          $0["id"] == credentialIdentity.recordIdentifier
            && URL(string: $0["url"] ?? "")?.host?.lowercased() == requestedHost
        })
      else {
        self.showNotice("This suggestion is out of date.",
          "Open RW Pass and unlock the published vault to refresh AutoFill.")
        return
      }
      let alert = UIAlertController(
        title: "Fill " + requestedHost,
        message: "Use " + (entry["username"] ?? "") + " for this service?", preferredStyle: .alert)
      alert.addAction(
        UIAlertAction(title: "Cancel", style: .cancel) { _ in self.cancel(.userCanceled) })
      alert.addAction(UIAlertAction(title: "Fill", style: .default) { _ in self.provide(entry) })
      self.present(alert, animated: true)
    }
  }
  @available(iOS 17.0, *)
  override func provideCredentialWithoutUserInteraction(
    for credentialRequest: any ASCredentialRequest
  ) {
    cancel(.userInteractionRequired)
  }
  @available(iOS 17.0, *)
  override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest)
  {
    guard credentialRequest is ASPasswordCredentialRequest,
      let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity
    else {
      cancel(.failed)
      return
    }
    prepareInterfaceToProvideCredential(for: identity)
  }
  override func prepareInterfaceForExtensionConfiguration() {
    loadViewIfNeeded()
    let button = UIButton(type: .system)
    button.setTitle("Enable RW Pass AutoFill", for: .normal)
    button.frame = CGRect(x: 20, y: 80, width: 320, height: 60)
    button.addTarget(self, action: #selector(configured), for: .touchUpInside)
    view.addSubview(button)
  }
  @objc private func configured() { extensionContext.completeExtensionConfigurationRequest() }
  @objc private func cancelTapped() {
    cancel(.userCanceled)
  }

  private func resetRequest() {
    pendingUnlock = nil
    authenticationContext?.invalidate()
    authenticationContext = nil
    authenticated = false
    entries.removeAll()
    table.tableHeaderView = nil
    table.isUserInteractionEnabled = false
    table.reloadData()
  }

  private func unlock(_ complete: @escaping ([[String: String]]) -> Void) {
    resetRequest()
    pendingUnlock = complete
    startAuthenticationIfReady()
  }

  // iOS can prepare a request before the extension is in the foreground.
  private func startAuthenticationIfReady() {
    guard visible, let complete = pendingUnlock else { return }
    pendingUnlock = nil
    // Require a fresh biometric decision before reading any credential. Pass
    // the same context to Keychain so its biometryCurrentSet ACL still applies.
    let context = LAContext()
    context.localizedFallbackTitle = ""
    context.touchIDAuthenticationAllowableReuseDuration = 0
    authenticationContext = context
    Task { [weak self] in
      do {
        let authorized = try await context.evaluatePolicy(
          .deviceOwnerAuthenticationWithBiometrics,
          localizedReason: "Unlock credentials for AutoFill")
        guard let self, self.authenticationContext === context else { return }
        guard authorized else {
          self.cancel(.userCanceled)
          return
        }
        let entries = try await Task.detached(priority: .userInitiated) {
          guard let data = try RWKeychain.read("autofill.entries", context: context) else {
            return nil as [[String: String]]?
          }
          return try JSONDecoder().decode([[String: String]].self, from: data)
        }.value
        guard self.authenticationContext === context else { return }
        guard let entries else {
          self.showNotice("No vault is available for AutoFill.",
            "Open RW Pass and unlock your vault. In Settings → Autofill, turn on “Publish this vault to system autofill”.")
          return
        }
        context.invalidate()
        self.authenticationContext = nil
        self.authenticated = true
        self.table.isUserInteractionEnabled = true
        complete(entries)
      } catch {
        guard let self, self.authenticationContext === context else { return }
        if let failure = error as? LAError {
          switch failure.code {
          case .userCancel, .systemCancel, .appCancel:
            self.cancel(.userCanceled)
          default:
            self.showNotice("Authentication failed.", failure.localizedDescription)
          }
        } else {
          self.showNotice("Could not read the protected AutoFill copy.",
            "Open RW Pass and unlock the published vault to refresh it, then try again.")
        }
      }
    }
  }

  private func cancel(_ code: ASExtensionError.Code) {
    resetRequest()
    extensionContext.cancelRequest(
      withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue))
  }
  private func provide(_ entry: [String: String]) {
    guard authenticated else {
      cancel(.userInteractionRequired)
      return
    }
    resetRequest()
    guard let user = entry["username"], let password = entry["password"] else {
      cancel(.failed)
      return
    }
    extensionContext.completeRequest(
      withSelectedCredential: ASPasswordCredential(user: user, password: password),
      completionHandler: nil)
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    entries.count
  }
  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
    let entry = entries[indexPath.row]
    cell.textLabel?.text = entry["title"]
    cell.detailTextLabel?.text = entry["username"]
    return cell
  }
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard authenticated, entries.indices.contains(indexPath.row) else {
      cancel(.userInteractionRequired)
      return
    }
    provide(entries[indexPath.row])
  }
}
