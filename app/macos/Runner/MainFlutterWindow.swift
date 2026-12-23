import Cocoa
import FlutterMacOS
import SafariServices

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
