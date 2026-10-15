import AuthenticationServices
import UIKit

final class CredentialProviderViewController: ASCredentialProviderViewController, UITableViewDataSource, UITableViewDelegate {
  private var entries: [[String: String]] = []
  private let table = UITableView()
  private var authenticated = false
  private var requestToken = UUID()
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    table.frame = view.bounds; table.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    table.dataSource = self; table.delegate = self; view.addSubview(table)
  }
  override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    loadViewIfNeeded()
    unlock { all in
      let hosts = serviceIdentifiers.compactMap { URL(string: $0.identifier)?.host ?? $0.identifier }.map { $0.lowercased() }
      self.entries = all.filter { entry in
        guard !hosts.isEmpty else {return true}
        guard let raw = entry["url"], let host = URL(string: raw)?.host?.lowercased() else {return false}
        return hosts.contains(host)
      }
      let label = UILabel(frame: CGRect(x: 16, y: 0, width: self.table.bounds.width - 32, height: 80))
      label.text = "Choose a credential for: " + hosts.joined(separator: ", "); label.numberOfLines = 0; label.textAlignment = .center
      self.table.tableHeaderView = label
      self.table.reloadData()
      if self.entries.isEmpty {
        let label = UILabel(frame: self.table.bounds); label.text = "No matching credentials. Open RW Pass to publish your vault."; label.numberOfLines = 0; label.textAlignment = .center; self.table.backgroundView = label
      }
    }
  }
  override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
    cancel(.userInteractionRequired)
  }
  override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
    unlock { entries in
      let requestedHost = (URL(string: credentialIdentity.serviceIdentifier.identifier)?.host ?? credentialIdentity.serviceIdentifier.identifier).lowercased()
      guard let entry = entries.first(where: { $0["id"] == credentialIdentity.recordIdentifier && URL(string: $0["url"] ?? "")?.host?.lowercased() == requestedHost }) else {self.cancel(.credentialIdentityNotFound); return}
      let alert = UIAlertController(title: "Fill " + requestedHost, message: "Use " + (entry["username"] ?? "") + " for this service?", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in self.cancel(.userCanceled) })
      alert.addAction(UIAlertAction(title: "Fill", style: .default) { _ in self.provide(entry) })
      self.present(alert, animated: true)
    }
  }
  @available(iOS 17.0, *)
  override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
    cancel(.userInteractionRequired)
  }
  @available(iOS 17.0, *)
  override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
    guard credentialRequest is ASPasswordCredentialRequest,
          let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity else {cancel(.failed); return}
    prepareInterfaceToProvideCredential(for: identity)
  }
  override func prepareInterfaceForExtensionConfiguration() {
    loadViewIfNeeded()
    let button = UIButton(type: .system); button.setTitle("Enable RW Pass AutoFill", for: .normal)
    button.frame = CGRect(x: 20, y: 80, width: 320, height: 60)
    button.addTarget(self, action: #selector(configured), for: .touchUpInside); view.addSubview(button)
  }
  @objc private func configured() {extensionContext.completeExtensionConfigurationRequest()}
  private func unlock(_ complete: @escaping ([[String: String]]) -> Void) {
    authenticated = false; entries.removeAll(); table.reloadData(); table.isUserInteractionEnabled = false
    let token = UUID(); requestToken = token
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        guard let data = try RWKeychain.read("autofill.entries"), let entries = try JSONSerialization.jsonObject(with: data) as? [[String: String]] else {DispatchQueue.main.async {self.cancel(.credentialIdentityNotFound)}; return}
        DispatchQueue.main.async {
          guard self.requestToken == token else {return}
          self.authenticated = true; self.table.isUserInteractionEnabled = true; complete(entries)
        }
      } catch {DispatchQueue.main.async {self.cancel(.userCanceled)}}
    }
  }
  private func cancel(_ code: ASExtensionError.Code) {
    authenticated = false; requestToken = UUID(); entries.removeAll(); table.reloadData(); table.isUserInteractionEnabled = false
    extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue))
  }
  private func provide(_ entry: [String: String]) {
    guard authenticated else {cancel(.userInteractionRequired); return}
    authenticated = false; requestToken = UUID()
    guard let user = entry["username"], let password = entry["password"] else {cancel(.failed); return}
    extensionContext.completeRequest(withSelectedCredential: ASPasswordCredential(user: user, password: password), completionHandler: nil)
    entries.removeAll()
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {entries.count}
  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil); let entry = entries[indexPath.row]
    cell.textLabel?.text = entry["title"]; cell.detailTextLabel?.text = entry["username"]; return cell
  }
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard authenticated, entries.indices.contains(indexPath.row) else {cancel(.userInteractionRequired); return}
    provide(entries[indexPath.row])
  }
}
