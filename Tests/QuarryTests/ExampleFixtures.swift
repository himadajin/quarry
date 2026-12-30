import Foundation
import XCTest

@testable import QuarryKit

enum Examples {
  static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let lilyViews = ["front", "left", "right"]

  static func requirePlainBase(compareWithBlender: Bool = false) throws {
    var paths = ["local/plain-base.glb"]
    if compareWithBlender { paths.append("local/plain-base.json") }
    try require(
      paths, asPair: compareWithBlender,
      setup:
        "Provide local/plain-base.blend and run make plain-base (docs/examples/character-deformation.md)"
    )
  }

  static func requireLily(withBase: Bool) throws {
    var paths = lilyViews.map { "local/lily-references/image-\($0).png" }
    var setup = "Provide the original PNGs"
    if withBase {
      paths.append("local/lily-bangs-base.glb")
      setup += " and local/lily.blend, then run make local/lily-bangs-base.glb"
    }
    try require(paths, setup: setup + " (docs/examples/lily-bangs.md)")
  }

  private static func require(_ paths: [String], asPair: Bool = false, setup: String) throws {
    let missing = paths.filter {
      !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
    }
    guard !missing.isEmpty else { return }
    let message = "Missing \(missing.joined(separator: ", ")). \(setup)"
    if asPair && missing.count < paths.count { throw Diagnostic(message) }
    throw XCTSkip(message)
  }
}

extension String {
  func replacingFixture(_ old: String, with new: String, count: Int = 1) throws -> String {
    let matches = components(separatedBy: old).count - 1
    guard matches == count, matches > 0, old != new else {
      throw Diagnostic("Expected \(count) replacements of '\(old)', found \(matches)")
    }
    return replacingOccurrences(of: old, with: new)
  }
}
