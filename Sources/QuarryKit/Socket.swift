import Darwin
import Foundation

// One bounded, newline-terminated JSON request and reply per connection.
enum Socket {
  struct Inactive: Error, CustomStringConvertible {
    let description =
      "No active session for this file. Start 'quarry view FILE' and check 'quarry sessions'."
  }

  static func failure(_ operation: String) -> Diagnostic {
    Diagnostic("\(operation): \(String(cString: strerror(errno)))")
  }

  private static func open(_ url: URL, listening: Bool) throws -> Int32 {
    var address = sockaddr_un()
    let bytes = url.path.utf8CString
    let length = MemoryLayout<sockaddr_un>.size
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(length)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw Diagnostic("Unix socket path is too long")
    }
    withUnsafeMutableBytes(of: &address.sun_path) {
      $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw failure("socket") }
    do {
      if listening {
        if unlink(url.path) != 0 && errno != ENOENT { throw failure("unlink stale socket") }
      } else {
        try configure(fd, timeout: 15)
      }
      let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
          listening
            ? Darwin.bind(fd, ptr, socklen_t(length)) : Darwin.connect(fd, ptr, socklen_t(length))
        }
      }
      if result != 0 {
        if !listening && (errno == ENOENT || errno == ECONNREFUSED) {
          throw Inactive()
        }
        if !listening && (errno == EPERM || errno == EACCES) {
          throw Diagnostic(
            "Permission denied connecting to the Quarry Unix socket. Check sandbox permissions.")
        }
        throw failure(listening ? "bind" : "connect")
      }
      if listening {
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, Darwin.listen(fd, 8) == 0 else {
          throw failure("listen")
        }
      }
      return fd
    } catch {
      close(fd)
      throw error
    }
  }

  static func listen(at url: URL) throws -> Int32 { try open(url, listening: true) }

  static func configure(_ fd: Int32, timeout: Int) throws {
    var yes: Int32 = 1
    var tv = timeval(tv_sec: timeout, tv_usec: 0)
    let size = socklen_t(MemoryLayout<timeval>.size)
    guard fcntl(fd, F_SETFL, 0) == 0,
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0,
      setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, size) == 0,
      setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, size) == 0
    else { throw failure("configure socket") }
  }

  static func call(_ request: Request, at url: URL) throws -> Reply {
    let fd = try open(url, listening: false)
    defer { close(fd) }
    if case .variants = request { try configure(fd, timeout: 120) }
    try send(request, to: fd)
    return try receive(from: fd)
  }

  static func send<T: Encodable>(_ message: T, to fd: Int32) throws {
    var bytes = try JSONEncoder().encode(message)
    bytes.append(10)
    try bytes.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let n = Darwin.send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw failure("send") }
        offset += n
      }
    }
  }

  static func receive<T: Decodable>(from fd: Int32) throws -> T {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.count < 65536 {
      let n = recv(fd, &buffer, min(4096, 65536 - data.count), 0)
      if n < 0 && errno == EINTR { continue }
      if n < 0 { throw failure("receive") }
      guard n > 0 else { throw Diagnostic("Session closed before completing the reply") }
      if let end = buffer[..<n].firstIndex(of: 10) {
        data.append(contentsOf: buffer[..<end])
        return try JSONDecoder().decode(T.self, from: data)
      }
      data.append(contentsOf: buffer[..<n])
    }
    throw Diagnostic("Session message too large")
  }
}
