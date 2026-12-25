#if !RW_PASS_APP_STORE
import AppKit
import ApplicationServices
import Security

// Owned by DesktopBridge. Only a short-lived target is retained between calls,
// never the credential or a reference to the clipboard.
final class AutoType {
  static func permission(prompt: Bool) -> Bool {
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
  }

  private static func trusted(_ app: NSRunningApplication) -> Bool {
    guard let bundle = app.bundleIdentifier else { return false }
    let teams = ["com.google.Chrome": "EQHXZ8M8AV", "org.mozilla.firefox": "43AQ936H96",
                 "com.openai.codex": "2DC432GLL2", "com.microsoft.edgemac": "UBF8T346G9",
                 "com.brave.Browser": "KL8N8XSYF4"]
    let signer: String
    if bundle == "com.apple.Safari" {
      signer = "anchor apple"
    } else if let team = teams[bundle] {
      signer = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    } else {
      return false
    }
    let rule = "identifier \"\(bundle)\" and \(signer)"
    var requirement: SecRequirement?
    var code: SecCode?
    let attributes = [kSecGuestAttributePid as String: app.processIdentifier] as CFDictionary
    return SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess
      && SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess
      && code != nil && requirement != nil
      && SecCodeCheckValidity(code!, [], requirement) == errSecSuccess
  }

  private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
  }

  private static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }

  static func matches(_ url: URL, origin: String) -> Bool {
    guard let expected = URL(string: origin), expected.scheme == "https",
          url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
          let host = url.host, !host.isEmpty else { return false }
    return host.lowercased() == expected.host?.lowercased() && (url.port ?? 443) == (expected.port ?? 443)
  }

  static func accepts(kind: String, role: String, secure: Bool) -> Bool {
    switch kind {
    case "USERNAME": return !secure && ["AXTextField", "AXComboBox"].contains(role)
    case "PASSWORD": return secure && role == "AXTextField"
    case "TOTP": return ["AXTextField", "AXIncrementor", "AXSpinButton"].contains(role)
    default: return false
    }
  }

  // A tab must change the field and must stay within the same document.
  static func acceptsTransition(afterTab: Bool, sameField: Bool, sameWindow: Bool,
                                samePage: Bool, sameURL: Bool) -> Bool {
    sameWindow && samePage && sameURL && (afterTab != sameField)
  }

  private struct Focus {
    let field: AXUIElement
    let page: AXUIElement
    let window: AXUIElement
    let url: URL
  }

  private static func focus(_ app: NSRunningApplication, origin: String) -> Focus? {
    guard !app.isTerminated, NSWorkspace.shared.frontmostApplication == app,
          CGEventSource.flagsState(.combinedSessionState).intersection(
            [.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty else { return nil }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 0.2)
    guard let window = element(target, kAXFocusedWindowAttribute),
          let field = element(target, kAXFocusedUIElementAttribute) else { return nil }
    var node = field
    var found: Focus?
    // Reject cross-origin frames, browser chrome, native chat boxes and
    // incomplete accessibility trees. Never take an origin from the caller.
    for _ in 0..<64 {
      if CFEqual(node, window) { return found }
      guard let role = attribute(node, kAXRoleAttribute) as? String else { return nil }
      if role == "AXWebArea" {
        guard let url = attribute(node, kAXURLAttribute) as? URL, matches(url, origin: origin) else { return nil }
        if found == nil { found = Focus(field: field, page: node, window: window, url: url) }
      }
      guard let parent = element(node, kAXParentAttribute) else { return nil }
      node = parent
    }
    return nil
  }

  private let app: NSRunningApplication
  private let origin: String
  private let started = ProcessInfo.processInfo.systemUptime
  private var previous: Focus
  private var afterTab = false
  private var continuation: String?

  init?(origin: String) {
    guard Self.permission(prompt: false), CGPreflightPostEventAccess(),
          let app = NSWorkspace.shared.frontmostApplication, Self.trusted(app),
          let focus = Self.focus(app, origin: origin) else { return nil }
    self.app = app
    self.origin = origin
    self.previous = focus
  }

  private func checkedFocus() -> Focus? {
    guard ProcessInfo.processInfo.systemUptime - started < 6,
          let now = Self.focus(app, origin: origin),
          Self.acceptsTransition(afterTab: afterTab, sameField: CFEqual(now.field, previous.field),
                                 sameWindow: CFEqual(now.window, previous.window),
                                 samePage: CFEqual(now.page, previous.page),
                                 sameURL: now.url == previous.url) else { return nil }
    return now
  }

  static func events(tab: Bool, text: String) -> (CGEvent, CGEvent)? {
    if tab {
      guard text.isEmpty else { return nil }
    } else {
      guard text.unicodeScalars.count == 1,
            text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
    }
    let key: CGKeyCode = tab ? 48 : 0
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return nil }
    down.flags = []
    up.flags = []
    if !tab {
      var units = Array(text.utf16)
      defer { units.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    }
    return (down, up)
  }

  func send(_ args: [String: Any]) -> Bool {
    guard let kind = args["kind"] as? String, let target = checkedFocus() else { return false }
    let field = target.field
    let tab = kind == "TAB"
    let text = args["value"] as? String ?? ""
    if !tab {
      let secure = Self.attribute(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
      guard let role = Self.attribute(field, kAXRoleAttribute) as? String,
            Self.accepts(kind: kind, role: role, secure: secure),
            Self.attribute(field, kAXEnabledAttribute) as? Bool == true else { return false }
      if let continuation = continuation {
        guard continuation == kind else { return false }
      } else {
        if let n = Self.attribute(field, kAXNumberOfCharactersAttribute) as? Int, n > 0 { return false }
        if let value = Self.attribute(field, kAXValueAttribute) as? String, !value.isEmpty { return false }
      }
    }
    guard let (down, up) = Self.events(tab: tab, text: text) else { return false }
    guard let last = checkedFocus(), CFEqual(last.field, field) else { return false }
    down.postToPid(app.processIdentifier)
    up.postToPid(app.processIdentifier)
    previous = target
    afterTab = tab
    continuation = tab ? nil : kind
    return true
  }
}
#endif
