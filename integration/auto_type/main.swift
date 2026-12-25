// Exercise the macOS guard and actual event encoding without posting to any app.
import CoreGraphics
import Foundation

let origin = "https://example.org"
for url in ["https://example.org/login", "https://EXAMPLE.ORG:443/"] {
  precondition(AutoType.matches(URL(string: url)!, origin: origin))
}
for url in ["http://example.org", "https://sub.example.org", "https://example.org.test",
            "https://example.org:8443", "https://example.org@example.test",
            "https://other@example.org"] {
  precondition(!AutoType.matches(URL(string: url)!, origin: origin))
}
precondition(AutoType.accepts(kind: "PASSWORD", role: "AXTextField", secure: true))
precondition(!AutoType.accepts(kind: "PASSWORD", role: "AXTextField", secure: false))
precondition(!AutoType.accepts(kind: "USERNAME", role: "AXSecureTextField", secure: true))
precondition(!AutoType.accepts(kind: "TOTP", role: "AXTextArea", secure: false))
precondition(AutoType.accepts(kind: "TOTP", role: "AXSpinButton", secure: false))
for tab in [true, false] {
  for field in [true, false] {
    for window in [true, false] {
      for page in [true, false] {
        for url in [true, false] {
          let allowed = AutoType.acceptsTransition(afterTab: tab, sameField: field,
                                                  sameWindow: window, samePage: page, sameURL: url)
          precondition(allowed == (window && page && url && (tab ? !field : field)))
        }
      }
    }
  }
}

for invalid in ["", "\r", "\t", "\n", "{ENTER}", "\u{2028}", "ab"] {
  precondition(AutoType.events(tab: false, text: invalid) == nil)
}
for text in ["A", "Ñ", "@", "}", "🔑"] {
  let (down, up) = AutoType.events(tab: false, text: text)!
  precondition(down.type == .keyDown && up.type == .keyUp)
  precondition(down.flags.isEmpty && up.flags.isEmpty)
  var bytes = [UniChar](repeating: 0, count: 4)
  var length = 0
  down.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &bytes)
  precondition(String(decoding: bytes.prefix(length), as: UTF16.self) == text)
}
let (tab, _) = AutoType.events(tab: true, text: "")!
precondition(tab.getIntegerValueField(.keyboardEventKeycode) == 48)
print("Auto-Type destination, focus, field and keyboard checks passed")
