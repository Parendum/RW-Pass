import Cocoa
import FlutterMacOS
import SafariServices
import Security

class MainFlutterWindow: NSWindow {
  private var platformBridge: PlatformBridge?
  private(set) var desktopBridge: DesktopBridge?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    RegisterGeneratedPlugins(registry: flutterViewController)
    platformBridge = PlatformBridge(messenger: flutterViewController.engine.binaryMessenger)
    desktopBridge = DesktopBridge(window: self, messenger: flutterViewController.engine.binaryMessenger)
    super.awakeFromNib()
  }
}

/// The status item retains a route back to the still-running Flutter window.
/// Closing requests a graceful Dart exit whenever closing to the tray is off.
final class DesktopBridge: NSObject, NSWindowDelegate {
  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private var item: NSStatusItem?
  private var closeToTray = true
  private var quitPending = false
  private let vaultAccess = VaultAccess()
  #if !RW_PASS_APP_STORE
  private var autoType: AutoType?
  #endif
  private var safariHelper: Process?
  private var safariLifetime: Pipe?
  private var backgroundObservers: [(NotificationCenter, NSObjectProtocol)] = []
  private(set) var allowExit = false

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "rw_pass/desktop", binaryMessenger: messenger)
    super.init()
    window.delegate = self
    observeBackgrounding()
    installTray()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(false); return }
      switch call.method {
      #if !RW_PASS_APP_STORE
      case "autoTypePermission", "autoTypeBegin", "autoTypeSend", "autoTypeEnd":
        guard !self.vaultAccess.sandboxed else { result(false); return }
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "autoTypePermission":
          result(AutoType.permission(prompt: args["prompt"] as? Bool == true))
        case "autoTypeBegin":
          self.autoType = AutoType(origin: args["origin"] as? String ?? "")
          result(self.autoType != nil)
        case "autoTypeSend":
          let sent = self.autoType?.send(args) == true
          if !sent { self.autoType = nil }
          result(sent)
        default:
          self.autoType = nil
          result(true)
        }
      #endif
      case "isSandboxed":
        result(self.vaultAccess.sandboxed)
      case "authorizeFile":
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String,
              let window = self.window, self.vaultAccess.sandboxed else { result(false); return }
        self.vaultAccess.authorize(path, folder: args["folder"] as? Bool == true, window: window, reply: result)
      case "configure":
        let args = call.arguments as? [String: Any]
        self.closeToTray = args?["closeToTray"] as? Bool ?? true
        if self.closeToTray { self.installTray() }
        else {
          self.removeTray()
          self.show()
        }
        result(true)
      case "safari":
        let args = call.arguments as? [String: Any]
        result(self.configureSafari(enabled: args?["enabled"] as? Bool ?? false))
      case "safariPreferences":
        SFSafariApplication.showPreferencesForExtension(
          withIdentifier: "wang.ruiz.rwpass.SafariWebExtension"
        ) { error in DispatchQueue.main.async { result(error == nil) } }
      case "show":
        self.show()
        result(true)
      case "quit":
        result(true)
        DispatchQueue.main.async {
          self.allowExit = true
          NSApp.terminate(nil)
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func configureSafari(enabled: Bool) -> Bool {
    if !enabled {
      safariLifetime?.fileHandleForWriting.closeFile()
      safariLifetime = nil
      safariHelper = nil
      return true
    }
    if safariHelper?.isRunning == true { return true }
    guard let group = Bundle.main.object(forInfoDictionaryKey: "RWSafariGroup") as? String,
          let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
          let binary = Bundle.main.url(forAuxiliaryExecutable: "rw-pass-browser-host")
    else { return false }
    let task = Process()
    let lifetime = Pipe()
    task.executableURL = binary
    task.arguments = ["--safari", url.path]
    task.standardInput = lifetime
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do {
      try task.run()
      safariLifetime = lifetime
      safariHelper = task
      return true
    } catch { return false }
  }

  private func installTray() {
    guard item == nil else { return }
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = status.button {
      if let image = NSImage(named: NSImage.Name("TrayIcon"))?.copy() as? NSImage {
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        button.image = image
      } else {
        let image = NSApp.applicationIconImage.copy() as? NSImage
        image?.size = NSSize(width: 18, height: 18)
        button.image = image
      }
      button.toolTip = "RW Pass"
    }
    let menu = NSMenu()
    for (title, action) in [("Show RW Pass", #selector(showAction)), ("Lock", #selector(lockAction)), ("Quit", #selector(quitAction))] {
      let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
      menuItem.target = self
      menu.addItem(menuItem)
    }
    status.menu = menu
    item = status
  }

  private func removeTray() {
    if let item = item { NSStatusBar.system.removeStatusItem(item) }
    item = nil
  }

  private func observeBackgrounding() {
    let workspace = NSWorkspace.shared.notificationCenter
    let notifications: [(NotificationCenter, Notification.Name)] = [
      (NotificationCenter.default, NSApplication.didHideNotification),
      (workspace, NSWorkspace.sessionDidResignActiveNotification),
      (workspace, NSWorkspace.screensDidSleepNotification),
      (workspace, NSWorkspace.willSleepNotification),
      // Best-effort system signal; the notification name is undocumented.
      (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")),
    ]
    for (center, name) in notifications {
      let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.backgrounded()
      }
      backgroundObservers.append((center, observer))
    }
  }

  private func backgrounded() {
    guard !allowExit else { return }
    channel.invokeMethod("backgrounded", arguments: nil)
  }

  func windowDidMiniaturize(_ notification: Notification) {
    backgrounded()
  }

  func show() {
    guard let window = window else { return }
    NSApp.unhide(nil)
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func requestQuit() {
    show()
    guard !quitPending else { return }
    quitPending = true
    channel.invokeMethod("quit", arguments: nil) { [weak self] _ in self?.quitPending = false }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if allowExit { return true }
    if closeToTray {
      if item != nil {
        sender.orderOut(nil)
        backgrounded()
      }
      else { sender.miniaturize(nil) }
    } else { requestQuit() }
    return false
  }

  @objc private func showAction() { show() }
  @objc private func lockAction() {
    channel.invokeMethod("lock", arguments: nil)
  }
  @objc private func quitAction() { requestQuit() }

  deinit {
    for (center, observer) in backgroundObservers { center.removeObserver(observer) }
    channel.setMethodCallHandler(nil)
    removeTray()
  }
}

// The Rust writer uses a lock and an atomic replacement beside the database.
// A save-panel grant to just the KDBX file cannot authorize those operations.
private final class VaultAccess {
  private var active = [String: URL]()
  private var panel: NSOpenPanel?

  var sandboxed: Bool {
    guard let task = SecTaskCreateFromSelf(nil) else { return false }
    return SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true
  }

  func authorize(_ path: String, folder: Bool, window: NSWindow, reply: @escaping FlutterResult) {
    guard path.hasPrefix("/"), panel == nil else { reply(false); return }
    let file = URL(fileURLWithPath: path, isDirectory: false)
    let target = (folder ? file.deletingLastPathComponent() : file).standardizedFileURL
    let id = (folder ? "vaultFolder:" : "keyFile:") + target.path
    if active[id] != nil { reply(true); return }
    let defaults = UserDefaults.standard
    func remember(_ url: URL) -> Bool {
      let options: URL.BookmarkCreationOptions = folder ? [.withSecurityScope] :
        [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
      guard let data = try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil,
                                             relativeTo: nil) else { return false }
      defaults.set(data, forKey: id)
      return true
    }
    var stale = false
    if let data = defaults.data(forKey: id),
       let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale),
       url.standardizedFileURL.path == target.path, url.startAccessingSecurityScopedResource() {
      active[id] = url
      if stale { _ = remember(url) }
      reply(true)
      return
    }
    // A key is individually selected with the system picker. Never request
    // permission for the entire directory containing a private key.
    if !folder {
      reply(FileManager.default.isReadableFile(atPath: target.path) && remember(target))
      return
    }
    let picker = NSOpenPanel()
    panel = picker
    picker.canChooseFiles = false
    picker.canChooseDirectories = true
    picker.allowsMultipleSelection = false
    picker.canCreateDirectories = false
    picker.directoryURL = target
    picker.message = "Allow RW Pass to save safely in “\(target.lastPathComponent)”. It creates a lock and a temporary file next to the vault. Choose only the vault’s folder."
    picker.prompt = "Allow Folder"
    picker.beginSheetModal(for: window) { response in
      self.panel = nil
      guard response == .OK, let url = picker.url,
            url.standardizedFileURL.path == target.path, remember(url) else {
        reply(false)
        return
      }
      reply(true)
    }
  }

  deinit {
    for url in active.values { url.stopAccessingSecurityScopedResource() }
  }
}
