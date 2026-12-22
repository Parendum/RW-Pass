import Darwin
import Foundation

enum SafariSocket {
  private static let limit = 1024 * 1024
  enum Failure: Error { case invalid, unavailable }

  static func exchange(_ request: [String: Any], at path: String) throws -> [String: Any] {
    guard request["action"] is String, request["clientID"] is String,
          JSONSerialization.isValidJSONObject(request) else { throw Failure.invalid }
    let body = try JSONSerialization.data(withJSONObject: request)
    guard body.count <= limit else { throw Failure.invalid }
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [UInt8(0)]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.invalid }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.unavailable }
    defer { close(fd) }
    var yes: Int32 = 1
    var timeout = timeval(tv_sec: 65, tv_usec: 0)
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0,
          setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
          setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    else { throw Failure.unavailable }
    let connected = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard connected == 0, getpeereid(fd, &uid, &gid) == 0, uid == getuid()
    else { throw Failure.unavailable }
    var size = UInt32(body.count)
    var frame = Data(bytes: &size, count: 4)
    frame.append(body)
    try frame.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let n = write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Failure.unavailable }
        offset += n
      }
    }
    func receive(_ count: Int) throws -> Data {
      var data = Data(count: count)
      try data.withUnsafeMutableBytes { buffer in
        var offset = 0
        while offset < count {
          let n = read(fd, buffer.baseAddress!.advanced(by: offset), count - offset)
          if n < 0 && errno == EINTR { continue }
          guard n > 0 else { throw Failure.unavailable }
          offset += n
        }
      }
      return data
    }
    _ = try withUnsafeMutableBytes(of: &size) { try receive(4).copyBytes(to: $0) }
    guard size > 0, size <= limit,
          let result = try JSONSerialization.jsonObject(with: receive(Int(size))) as? [String: Any]
    else { throw Failure.invalid }
    return result
  }
}
