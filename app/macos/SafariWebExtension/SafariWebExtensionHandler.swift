import Foundation
import SafariServices

// Safari invokes a new request handler for each message. Only forward framed
// protocol messages. Never log the payload or access a vault from this process.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
  func beginRequest(with context: NSExtensionContext) {
    let item = context.inputItems.first as? NSExtensionItem
    let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
    DispatchQueue.global(qos: .userInitiated).async {
      let response = NSExtensionItem()
      var reply: [String: Any] = ["unavailable": true]
      if let message = message,
         let group = Bundle.main.object(forInfoDictionaryKey: "RWSafariGroup") as? String,
         let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
         let result = try? SafariSocket.exchange(message, at: url.appendingPathComponent("rw.sock").path) {
        reply = result
      }
      response.userInfo = [SFExtensionMessageKey: reply]
      context.completeRequest(returningItems: [response])
    }
  }
}
