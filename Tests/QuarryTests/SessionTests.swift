import Darwin
import Foundation
import XCTest

@testable import QuarryKit

@MainActor final class SessionTests: XCTestCase {
  func testRoutingAndExclusiveOwnership() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let files = ["a", "b"].map { root.appendingPathComponent($0 + "/model.qr") }
    let infos = files.map { SessionInfo(file: $0) }
    defer {
      for info in infos {
        if let url = try? Session.endpoint(info.file) { unlink(url.path + ".lock") }
      }
    }
    func serve(_ info: SessionInfo) throws -> SessionServer {
      try SessionServer(info: info) { request in
        var reply = LookResponse(info)
        reply.camera = request.camera
        return reply
      }
    }

    // Simulate a process that exited without unlinking its socket.
    let stale = try Socket.listen(at: Session.endpoint(infos[0].file))
    close(stale)
    var servers = try infos.map(serve)
    XCTAssertThrowsError(try serve(infos[0]))
    let active = try Session.list().map(\.session)
    for (file, info) in zip(files, infos) {
      XCTAssertTrue(active.contains(info.session))
      let result = try await Task.detached {
        var request = LookRequest(file: file)
        request.camera = .right
        return try Session.look(request)
      }.value
      XCTAssertEqual(result.session, info.session)
      XCTAssertEqual(result.camera, .right)
    }
    servers.removeAll()
    XCTAssertThrowsError(try Session.look(LookRequest(file: files[0])))
    servers.append(try serve(infos[0]))
    XCTAssertEqual(servers.count, 1)
    servers.removeAll()
  }
}
