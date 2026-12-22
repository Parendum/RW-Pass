import Foundation
import Security
import LocalAuthentication

// Secrets remain in access-controlled Keychain items. No credential file is created.
enum RWKeychain {
  static let service = "wang.ruiz.rw-pass"
  static func query(_ account: String) -> [String: Any] {
    var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service, kSecAttrAccount as String: account]
    #if os(iOS)
    if let group = Bundle.main.object(forInfoDictionaryKey: "RWKeychainAccessGroup") as? String,
       !group.contains("$("), !group.isEmpty { q[kSecAttrAccessGroup as String] = group }
    #endif
    #if os(macOS)
    q[kSecUseDataProtectionKeychain as String] = true
    #endif
    return q
  }
  // Metadata only. A protected empty UTF-8 secret is still a present item.
  // Never retrieve kSecValueData or permit interactive authentication here.
  static func contains(_ account: String,
                       lookup: (CFDictionary) -> OSStatus = { SecItemCopyMatching($0, nil) }) throws -> Bool {
    let context = LAContext()
    context.interactionNotAllowed = true
    var q = query(account)
    q[kSecReturnAttributes as String] = true
    q[kSecReturnData as String] = false
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationContext as String] = context
    let status = lookup(q as CFDictionary)
    if status == errSecItemNotFound { return false }
    // A protected item can refuse even an attributes-only query without UI.
    // Offer a biometric attempt, never infer authentication or overwrite a key.
    // A locked Keychain can also return this status for a missing item.
    if status == errSecInteractionNotAllowed { return true }
    guard status == errSecSuccess else { throw failure(status) }
    return true
  }
  static func put(_ account: String, data: Data) throws {
    let context = LAContext()
    var reason: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &reason) else {
      throw reason ?? NSError(domain: service, code: -1, userInfo: [NSLocalizedDescriptionKey: "Biometrics are not enrolled"])
    }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                       [.biometryCurrentSet], &error) else {
      throw error!.takeRetainedValue() as Error
    }
    // Build the replacement before deleting. Add fails safely when provisioning is missing.
    var q = query(account)
    q[kSecAttrAccessControl as String] = access
    q[kSecValueData as String] = data
    let added = SecItemAdd(q as CFDictionary, nil)
    if added == errSecDuplicateItem {
      let update: [String: Any] = [kSecValueData as String: data, kSecAttrAccessControl as String: access]
      let status = SecItemUpdate(query(account) as CFDictionary, update as CFDictionary)
      guard status == errSecSuccess else { throw failure(status) }
    } else if added != errSecSuccess { throw failure(added) }
  }
  static func read(_ account: String) async throws -> Data? {
    let context = LAContext()
    defer { context.invalidate() }
    context.touchIDAuthenticationAllowableReuseDuration = 0
    context.localizedFallbackTitle = ""
    // Require a new biometric decision even if Keychain would return silently.
    guard try await context.evaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      localizedReason: "Unlock your RW Pass vault"
    ) else { throw failure(errSecAuthFailed) }
    return try await Task.detached(priority: .userInitiated) {
      try readProtectedData(account, context: context)
    }.value
  }
  private static func readProtectedData(_ account: String, context: LAContext) throws -> Data? {
    var q = query(account)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationContext as String] = context
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data else { throw failure(status) }
    return data
  }
  static func delete(_ account: String) throws {
    let status = SecItemDelete(query(account) as CFDictionary)
    if status != errSecSuccess && status != errSecItemNotFound { throw failure(status) }
  }
  static func failure(_ status: OSStatus) -> NSError {
    NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain operation failed"])
  }
}
