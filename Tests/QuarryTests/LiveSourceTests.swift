import Foundation
import XCTest

@testable import QuarryKit

@MainActor final class LiveSourceTests: XCTestCase {
  private var updates: [Update] = []

  private func waitFor(_ count: Int) async throws {
    let end = ContinuousClock.now + .seconds(4)
    while updates.count < count, ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(10))
    }
    guard updates.count == count else {
      throw Diagnostic("expected \(count) updates, received \(updates.count)")
    }
  }

  private func source(_ size: Int) -> Data {
    Data("fn main() -> Mesh { cube(mm(\(size))) }".utf8)
  }

  func testIdlePollingSkipsContentsButDetectsUnreportedAssetReplacement() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("main.qr")
    let asset = dir.appendingPathComponent("part.glb")
    try Data(#"fn main() -> Mesh { load_mesh("part.glb") }"#.utf8).write(to: file)
    let bytes = Data(repeating: 0, count: 64)
    try bytes.write(to: asset)
    let loader = Loader()
    let first = try await loader.read(file, excluding: nil, compiler: nil)
    let initial = try XCTUnwrap(first).snapshot
    XCTAssertEqual(initial.inputs.count, 1)
    func checkIdle(_ snapshot: Loader.Snapshot) async throws {
      let poll = try await loader.read(file, excluding: snapshot, compiler: nil, poll: true) {
        url in
        XCTFail("An idle poll read \(url.path)")
        return FileSnapshot(url)
      }
      XCTAssertNil(poll)
    }
    try await checkIdle(initial)
    // Atomic replacement by identical bytes changes the watch, not the revision.
    try bytes.write(to: asset, options: .atomic)
    let same = try await loader.read(file, excluding: initial, compiler: nil, poll: true)
    let rearmed = try XCTUnwrap(same)
    XCTAssertNil(rearmed.result)
    try await checkIdle(rearmed.snapshot)
    // In-place overwrite of the same length, with no vnode notification.
    try Data(repeating: 1, count: bytes.count).write(to: asset)
    let changed = try await loader.read(
      file, excluding: rearmed.snapshot, compiler: nil, poll: true)
    XCTAssertNotNil(changed?.result)
    let next = try XCTUnwrap(changed).snapshot
    try await checkIdle(next)
    let replacement = source(125)
    let explicit = try await loader.read(file, excluding: next, compiler: nil) { url in
      url == file ? .contents(replacement) : FileSnapshot(url)
    }
    XCTAssertNotNil(
      explicit?.result, "An explicit refresh must compare bytes even with identical metadata")
  }

  func testRefreshReadsSavedBytesWithoutWaitingForWatcher() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try source(100).write(to: file)
    let watcher = LiveSource(file: file) { self.updates.append($0) }
    watcher.start()
    defer { watcher.stop() }
    let first = try await watcher.refresh()
    XCTAssertEqual(first, 1)
    try source(200).write(to: file, options: .atomic)
    let second = try await watcher.refresh()
    XCTAssertEqual(second, 2)
    XCTAssertEqual(try updates.last?.result.get().bounds.size.x, 0.2)
    let unchanged = try await watcher.refresh()
    XCTAssertEqual(unchanged, second)
    try FileManager.default.removeItem(at: file)
    let missing = try await watcher.refresh()
    XCTAssertEqual(missing, 3)
    XCTAssertThrowsError(try updates.last?.result.get())
    try source(200).write(to: file, options: .atomic)
    let restored = try await watcher.refresh()
    XCTAssertEqual(restored, 4)
    XCTAssertEqual(try updates.last?.result.get().bounds.size.x, 0.2)
  }

  func testOverwriteReplaceErrorDeleteAndRecover() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("test.qr")
    try source(100).write(to: file)
    let watcher = LiveSource(file: file) { self.updates.append($0) }
    watcher.start()
    defer { watcher.stop() }
    try await waitFor(1)
    try source(200).write(to: file)
    try await waitFor(2)
    try Data("fn main() -> Mesh { 0 }".utf8).write(to: file, options: .atomic)
    try await waitFor(3)
    XCTAssertThrowsError(try updates[2].result.get())
    try source(300).write(to: file, options: .atomic)
    try await waitFor(4)
    try FileManager.default.removeItem(at: file)
    try await waitFor(5)
    XCTAssertThrowsError(try updates[4].result.get())
    try source(400).write(to: file)
    try await waitFor(6)
    XCTAssertEqual(updates.map(\.revision), [1, 2, 3, 4, 5, 6])
    for (i, side) in [(0, 0.1), (1, 0.2), (3, 0.3), (5, 0.4)] {
      XCTAssertEqual(try updates[i].result.get().bounds.size.x, Float(side))
    }
  }

  func testFirstLoadErrorRecoversAndStopCancelsUpdates() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("invalid.qr")
    try Data("fn main() -> Mesh { let x = cube(1); x }".utf8).write(to: file)
    let watcher = LiveSource(file: file) { self.updates.append($0) }
    watcher.start()
    defer { watcher.stop() }
    try await waitFor(1)
    XCTAssertThrowsError(try updates[0].result.get()) { error in
      XCTAssertTrue(String(describing: error).contains("let x: Mesh"))
    }
    try source(40).write(to: file, options: .atomic)
    try await waitFor(2)
    XCTAssertEqual(try updates[1].result.get().bounds.size.x, 0.04)
    watcher.stop()
    try source(100).write(to: file)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(updates.count, 2)
  }

  func testLatestWinsEvenIfSaveHappensDuringCompile() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".qr")
    defer { try? FileManager.default.removeItem(at: file) }
    let old = source(100)
    let new = source(200)
    try old.write(to: file)
    let watcher = LiveSource(
      file: file,
      compiler: { data in
        if data == old { try new.write(to: file, options: .atomic) }
        return try Model(data)
      },
      onUpdate: { self.updates.append($0) }
    )
    watcher.start()
    defer { watcher.stop() }
    try await waitFor(1)
    XCTAssertEqual(try updates[0].result.get().bounds.size.x, 0.2)
    try new.write(to: file, options: .atomic)
    try await Task.sleep(for: .milliseconds(120))
    XCTAssertEqual(updates.count, 1)
  }
}
