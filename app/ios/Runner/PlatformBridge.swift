import Foundation
import LocalAuthentication
import AuthenticationServices
#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
import AppKit
#endif

final class PlatformBridge {
  private var channel: FlutterMethodChannel
  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "wang.ruiz.rw_pass/platform", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      if call.method == "biometricStatus" {
        let context = LAContext(); var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        result(["available": available, "label": context.biometryType == .faceID ? "Face ID" : "Touch ID", "weak": false]); return
      }
      if call.method == "autofillStatus" {
        #if os(iOS)
        var completed = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
          if !completed {completed = true; result(["available": true, "enabled": false])}
        }
        ASCredentialIdentityStore.shared.getState { state in DispatchQueue.main.async {
          guard !completed else {return}; completed = true
          result(["available": true, "enabled": state.isEnabled])
        } }
        #else
        result(["available": false, "enabled": false])
        #endif
        return
      }
      if call.method == "configureAutofill" {
        #if os(iOS)
        if #available(iOS 17.0, *) { ASSettingsHelper.openCredentialProviderAppSettings { error in DispatchQueue.main.async {result(error == nil)} } }
        else { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) { result($0) } }
        #else
        result(false)
        #endif
        return
      }
      if call.method == "readUnlockSecret" {
        Task { @MainActor in
          do {
            guard let id = args["vaultId"] as? String else { throw RWKeychain.failure(errSecParam) }
            guard let data = try await RWKeychain.read("unlock." + id) else {
              result(nil)
              return
            }
            guard let secret = String(data: data, encoding: .utf8) else {
              throw RWKeychain.failure(errSecDecode)
            }
            result(secret)
          } catch {
            result(FlutterError(code: "secure_storage_error", message: error.localizedDescription, details: nil))
          }
        }
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          var response: Any? = true
          switch call.method {
          case "hasUnlockSecret":
            guard let id = args["vaultId"] as? String else { throw RWKeychain.failure(errSecParam) }
            response = try RWKeychain.contains("unlock." + id)
          case "storeUnlockSecret":
            guard let id = args["vaultId"] as? String, let secret = args["secret"] as? String else { throw RWKeychain.failure(errSecParam) }
            try RWKeychain.put("unlock." + id, data: Data(secret.utf8))
          case "deleteUnlockSecret":
            guard let id = args["vaultId"] as? String else { throw RWKeychain.failure(errSecParam) }
            try RWKeychain.delete("unlock." + id)
          case "publishAutofill":
            #if os(iOS)
            guard let entries = args["entries"] as? [[String: String]] else { throw RWKeychain.failure(errSecParam) }
            try RWKeychain.put("autofill.entries", data: JSONSerialization.data(withJSONObject: entries))
            let identities = entries.compactMap { entry -> ASPasswordCredentialIdentity? in
              guard let id = entry["id"], let user = entry["username"], let url = entry["url"], !url.isEmpty else { return nil }
              return ASPasswordCredentialIdentity(serviceIdentifier: ASCredentialServiceIdentifier(identifier: url, type: .URL), user: user, recordIdentifier: id)
            }
            ASCredentialIdentityStore.shared.replaceCredentialIdentities(with: identities) { ok, error in DispatchQueue.main.async {result(error.map { FlutterError(code: "autofill_error", message: $0.localizedDescription, details: nil) } ?? (ok as Any))} }
            return
            #else
            response = false
            #endif
          case "clearAutofill":
            #if os(iOS)
            try RWKeychain.delete("autofill.entries")
            ASCredentialIdentityStore.shared.removeAllCredentialIdentities { ok, error in DispatchQueue.main.async {result(error.map { FlutterError(code: "autofill_error", message: $0.localizedDescription, details: nil) } ?? (ok as Any))} }
            return
            #else
            response = false
            #endif
          default: DispatchQueue.main.async {result(FlutterMethodNotImplemented)}; return
          }
          DispatchQueue.main.async {result(response)}
        } catch {DispatchQueue.main.async {result(FlutterError(code: "secure_storage_error", message: error.localizedDescription, details: nil))}}
      }
    }
  }
}
