import Foundation
import QuarryKit
import XCTest

@MainActor final class VariantTests: XCTestCase {
  func testValuesAndWireRoundTrip() throws {
    for (token, expected) in [
      ("-10mm", -0.01), ("mm(0)", 0), ("+1cm", 0.01), ("deg(180)", Double.pi), ("5e-2", 0.05),
    ] {
      let input = try VariantValue(token)
      XCTAssertEqual(input.value, expected)
      let data = try JSONEncoder().encode(input)
      XCTAssertEqual(try JSONDecoder().decode(VariantValue.self, from: data), input)
    }
    for token in ["", "nan", "inf", "mm", "1mmx", "3,4", "mm(-)", "1+1", "0); cube("] {
      XCTAssertThrowsError(try VariantValue(token), "\(token)")
    }
  }

  func testVariantLimitsCountUTF8Bytes() throws {
    let file = URL(fileURLWithPath: "/tmp/a.qr")
    let token = String(repeating: "0", count: 63) + "1"
    let value = try VariantValue("  " + token + "  ")
    XCTAssertEqual(value.value, 1)
    XCTAssertThrowsError(try VariantValue(token + "0")) { error in
      XCTAssertTrue(String(describing: error).contains("64 UTF-8 bytes"))
    }
    func request(_ parameter: String) throws -> VariantRequest {
      try VariantRequest(
        file: file, parameter: parameter, values: [value], views: [LookRequest(file: file)])
    }
    let name = String(repeating: "x", count: 256)
    XCTAssertNoThrow(try request(name))
    XCTAssertThrowsError(try request(String(name.dropLast()) + "é")) { error in
      XCTAssertTrue(String(describing: error).contains("256 UTF-8 bytes"))
    }
  }

  func testRequestBounds() throws {
    let file = URL(fileURLWithPath: "/tmp/a.qr")
    let input = try VariantValue("10mm")
    let view = LookRequest(file: file)
    func request(_ n: Int, _ views: [LookRequest]) throws -> VariantRequest {
      try VariantRequest(
        file: file, parameter: "x", values: Array(repeating: input, count: n), views: views)
    }
    let batch = try request(2, [view])
    let copy = try JSONDecoder().decode(VariantRequest.self, from: JSONEncoder().encode(batch))
    try copy.validate()
    XCTAssertEqual(copy.values, [input, input])
    XCTAssertThrowsError(try request(0, [view]))
    XCTAssertThrowsError(try request(17, [view]))
    XCTAssertThrowsError(try request(3, []))
    XCTAssertThrowsError(try request(3, Array(repeating: view, count: 5)))
    var invalid = view
    invalid.file += ".other"
    XCTAssertThrowsError(try request(3, [invalid]))
    invalid = view
    invalid.outputPath = "/tmp/not-an-output.png"
    XCTAssertThrowsError(try request(3, [invalid]))
  }

  func testSnapshotSurvivesBaseAndPerCandidateErrors() async throws {
    let data = Data("fn main(n: Int=2, d: Float=mm(n)*10)->Mesh { cube(d) }".utf8)
    let batch = try VariantBatch(model: Model(data), parameter: "n")
    let small = try await batch.evaluate(1)
    do {
      _ = try await batch.evaluate(1.5)
      XCTFail("Accepted fractional Int")
    } catch {
      XCTAssertTrue(String(describing: error).contains("Int"))
    }
    let big = try await batch.evaluate(3)
    XCTAssertEqual(small.bounds.size.x, 0.01)
    XCTAssertEqual(big.bounds.size.x, 0.03)
    XCTAssertNil(big.strandEnd)
    XCTAssertEqual(try Model(data).bounds.size.x, 0.02)
    XCTAssertThrowsError(try VariantBatch(model: Model(data), parameter: "missing"))
  }
}
