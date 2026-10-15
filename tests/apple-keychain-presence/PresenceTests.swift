import Foundation
import Security
import LocalAuthentication

// Run with the production RWKeychain source. The injected lookup checks the
// actual query without contacting Keychain, decrypting or displaying any UI.
@main struct PresenceTests {
  static func main() throws {
    var called = 0
    let present = try RWKeychain.contains("unlock.disposable-presence-unit-test") { query in
      called += 1
      let q = query as NSDictionary
      precondition(q[kSecAttrService] as? String == RWKeychain.service)
      precondition(q[kSecAttrAccount] as? String == "unlock.disposable-presence-unit-test")
      precondition(q[kSecReturnAttributes] as? Bool == true)
      precondition(q[kSecReturnData] as? Bool == false)
      precondition(q[kSecValueData] == nil)
      precondition((q[kSecUseAuthenticationContext] as? LAContext)?.interactionNotAllowed == true)
      precondition(q[kSecMatchLimit] as? String == kSecMatchLimitOne as String)
      return errSecSuccess // Includes a protected secret whose UTF-8 value is empty.
    }
    precondition(present && called == 1)
    let absent = try RWKeychain.contains("unlock.disposable-presence-unit-test", lookup: {_ in errSecItemNotFound})
    precondition(!absent)
    #if os(macOS)
    let protectedCandidate = try RWKeychain.contains("unlock.disposable-presence-unit-test", lookup: {_ in errSecInteractionNotAllowed})
    precondition(protectedCandidate)
    let errorCodes = [errSecUserCanceled, errSecMissingEntitlement, errSecAuthFailed]
    #else
    let errorCodes = [errSecInteractionNotAllowed, errSecUserCanceled, errSecMissingEntitlement, errSecAuthFailed]
    #endif
    for code in errorCodes {
      do {
        _ = try RWKeychain.contains("unlock.disposable-presence-unit-test", lookup: {_ in code})
        fatalError("A storage/authentication error was misreported as absent")
      } catch let error as NSError {
        precondition(error.code == Int(code))
      }
    }
    print("PASS: Apple metadata query requests no secret, forbids UI, preserves empty presence and platform-specific protected-item hints, and throws authentication/storage errors")
  }
}
