import CryptoKit
import Darwin
import Foundation

public enum ViewAngle: String, Codable, Sendable {
  case current, front, right, top
}

/// Fixed orthographic framing for visual comparisons. CLI and wire units are mm.
public struct DetailFrame: Codable, Sendable, Equatable {
  private let millimeters: SIMD4<Float>
  public var center: SIMD3<Float> { SIMD3(millimeters.x, millimeters.y, millimeters.z) / 1000 }
  public var height: Float { millimeters.w / 1000 }

  public init(_ argument: String) throws {
    let items = argument.split(separator: ",", omittingEmptySubsequences: false)
    let values = items.compactMap { Float($0) }
    guard items.count == 4, values.count == 4 else {
      throw Diagnostic("Expected --frame-mm X,Y,Z,HEIGHT")
    }
    try self.init(SIMD4(values))
  }

  private init(_ mm: SIMD4<Float>) throws {
    guard (0..<4).allSatisfy({ mm[$0].isFinite }) else {
      throw Diagnostic("--frame-mm requires finite coordinates and height")
    }
    guard (0..<3).allSatisfy({ abs(mm[$0]) <= 1e10 }) else {
      throw Diagnostic("--frame-mm X, Y and Z must each be within ±1e10 mm")
    }
    guard (0.001...1e10).contains(mm.w) else {
      throw Diagnostic("--frame-mm height must be in 0.001...1e10 mm")
    }
    millimeters = mm
  }

  public init(from decoder: Decoder) throws { try self.init(SIMD4<Float>(from: decoder)) }
  public func encode(to encoder: Encoder) throws {
    try millimeters.encode(to: encoder)
  }
}

public struct LookRequest: Codable, Sendable {
  public var file: String
  public var camera: ViewAngle = .current
  public var grid: Bool?
  public var width: Int?
  public var height: Int?
  public var frameMM: DetailFrame?
  public var reference: String?
  public var opacity: Float?
  public var contour: Bool?
  public var outputPath: String?

  public init(file: URL) { self.file = Session.canonical(file) }
}

public struct SessionInfo: Codable, Sendable {
  public let file: String
  public let session: UUID
  public let pid: Int32
  public init(file: URL) {
    self.file = Session.canonical(file)
    session = UUID()
    pid = getpid()
  }
}

public struct LookResponse: Codable, Sendable {
  public let session: UUID
  public let file: String
  public var revision: Int?
  public var displayedRevision: Int?
  public var camera: ViewAngle?
  public var grid: Bool?
  public var width: Int?
  public var height: Int?
  public var frameMM: DetailFrame?
  public var reference: String?
  public var opacity: Float?
  public var contour: Bool?
  public var mapping: ReferenceMapping?
  public var image: String?
  public var error: String?

  public init(_ info: SessionInfo) {
    session = info.session
    file = info.file
  }
}

enum Request: Codable, Sendable {
  case info
  case look(LookRequest)
  case variants(VariantRequest)
}
enum Reply: Codable, Sendable {
  case info(SessionInfo)
  case look(LookResponse)
  case variants(VariantReply)
  case failure(String)
}

public enum Session {
  // Use the same directory for GUI and command-line launches, regardless of TMPDIR.
  static func directory() throws -> URL {
    let url = URL(fileURLWithPath: "/private/tmp/quarry-\(geteuid())", isDirectory: true)
    if mkdir(url.path, 0o700) != 0 && errno != EEXIST {
      throw Socket.failure("create session directory")
    }
    var attributes = stat()
    guard lstat(url.path, &attributes) == 0, attributes.st_uid == geteuid(),
      attributes.st_mode & S_IFMT == S_IFDIR, attributes.st_mode & 0o777 == 0o700
    else { throw Diagnostic("Expected a private session directory at \(url.path)") }
    return url
  }

  static func canonical(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
  }

  static func endpoint(_ file: String) throws -> URL {
    let key = SHA256.hash(data: Data(file.utf8)).prefix(16).map { String(format: "%02x", $0) }
      .joined()
    return try directory().appendingPathComponent(key + ".sock")
  }

  public static func captureURL() throws -> URL {
    try directory().appendingPathComponent(UUID().uuidString + ".png")
  }

  public static func runDirectory(_ id: UUID) throws -> URL {
    try directory().appendingPathComponent("variants-" + id.uuidString, isDirectory: true)
  }

  /// No session is distinct from a failed session request. Never silently
  /// fall back to disk after the viewer has accepted a request.
  public static func variants(_ request: VariantRequest) throws -> VariantReply? {
    try request.validate()
    do {
      switch try Socket.call(.variants(request), at: endpoint(request.file)) {
      case .variants(let reply) where reply.file == request.file: return reply
      case .failure(let message): throw Diagnostic(message)
      default: throw Diagnostic("Unexpected reply from Quarry viewer")
      }
    } catch is Socket.Inactive {
      return nil
    }
  }

  public static func list() throws -> [SessionInfo] {
    let entries = try FileManager.default.contentsOfDirectory(
      at: directory(),
      includingPropertiesForKeys: nil)
    return try entries.filter { $0.pathExtension == "sock" }.compactMap { url in
      do {
        guard case .info(let info) = try Socket.call(.info, at: url) else {
          throw Diagnostic("Unexpected reply from Quarry viewer")
        }
        return info
      } catch is Socket.Inactive { return nil }
    }.sorted { $0.file < $1.file }
  }

  public static func look(_ request: LookRequest) throws -> LookResponse {
    switch try Socket.call(.look(request), at: endpoint(request.file)) {
    case .look(let reply) where reply.file == request.file:
      if let path = reply.image {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard let id = UUID(uuidString: name),
          path == (try directory()).appendingPathComponent(id.uuidString + ".png").path
        else { throw Diagnostic("Invalid session image path") }
      }
      return reply
    case .failure(let message): throw Diagnostic(message)
    default: throw Diagnostic("Unexpected reply from Quarry viewer")
    }
  }
}

public final class SessionServer {
  public typealias Capture = @MainActor @Sendable (LookRequest) async -> LookResponse
  public typealias Compare = @MainActor @Sendable (VariantRequest) async -> VariantReply
  private let events: DispatchSourceRead
  private let endpoint: URL
  private let lockFD: Int32

  public init(info: SessionInfo, compare: Compare? = nil, capture: @escaping Capture) throws {
    let url = try Session.endpoint(info.file)
    endpoint = url
    let lock = open(url.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard lock >= 0 else { throw Socket.failure("open session lock") }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      close(lock)
      throw Diagnostic("Another viewer owns the session for \(info.file)")
    }
    lockFD = lock
    let fd: Int32
    do {
      // A crashed process can leave a socket name but never a held file lock.
      fd = try Socket.listen(at: url)
    } catch {
      close(lock)
      throw error
    }

    let queue = DispatchQueue(label: "quarry.session.accept")
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    let slots = DispatchSemaphore(value: 8)
    source.setEventHandler {
      let client = accept(fd, nil, nil)
      guard client >= 0 else { return }
      guard slots.wait(timeout: .now()) == .success else {
        close(client)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        @Sendable func finish(_ reply: Reply) {
          defer {
            close(client)
            slots.signal()
          }
          try? Socket.send(reply, to: client)
        }
        do {
          try Socket.configure(client, timeout: 3)
          let request: Request = try Socket.receive(from: client)
          switch request {
          case .info: finish(.info(info))
          case .look(let look) where look.file == info.file:
            Task {
              let response = await capture(look)
              finish(.look(response))
            }
          case .variants(let batch) where batch.file == info.file:
            guard let compare else {
              finish(.failure("This viewer does not support variants"))
              return
            }
            try batch.validate()
            Task { finish(.variants(await compare(batch))) }
          default: finish(.failure("Session document changed"))
          }
        } catch { finish(.failure("Invalid session request")) }
      }
    }
    source.setCancelHandler { close(fd) }
    events = source
    source.resume()
  }

  deinit {
    events.cancel()
    unlink(endpoint.path)
    close(lockFD)
  }
}
