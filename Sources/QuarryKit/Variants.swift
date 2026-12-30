import CQuarry
import Foundation

/// Only the owner of a batch can advance its per-request geometry cache.
/// The base program, GLBs and reference pixels are immutable snapshots.
public actor VariantBatch {
  private final class Storage {
    let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { qr_variants_free(handle) }
  }
  private let storage: Storage
  private let references: [Reference]
  private let imported: Bool

  public init(model: Model, parameter: String) throws {
    guard !parameter.isEmpty, !parameter.utf8.contains(0) else {
      throw Diagnostic("Expected a main parameter name")
    }
    guard let handle = qr_variants(model.geometry.handle, parameter) else {
      throw Diagnostic("Could not prepare variants")
    }
    let owner = Storage(handle)
    if let error = qr_variants_error(handle) { throw Diagnostic(String(cString: error)) }
    storage = owner
    references = model.references
    imported = model.imported
  }

  public func evaluate(_ value: Double) throws -> Model {
    try Model(
      variant: qr_variant(storage.handle, value), imported: imported, references: references)
  }
}

/// The numeric token is the single source of truth for the caption and
/// actual input, including when the request arrives over the session socket.
public struct VariantValue: Codable, Sendable, Equatable {
  public let input: String
  public let value: Double

  public init(_ token: String) throws {
    input = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard input.utf8.count <= 64 else {
      throw Diagnostic("Each --values entry must be at most 64 UTF-8 bytes")
    }
    var number = input[...]
    var unit = ""
    for name in ["mm", "cm", "deg"] {
      if input.hasSuffix(name) {
        number = number.dropLast(name.count)
      } else if input.hasPrefix(name + "("), input.hasSuffix(")") {
        number = number.dropFirst(name.count + 1).dropLast()
      } else {
        continue
      }
      unit = name
      break
    }
    guard let scalar = Double(number), scalar.isFinite else {
      throw Diagnostic("Invalid variant '\(input)'. Expected a finite number, e.g. -0.01 or -10mm")
    }
    switch unit {
    case "mm": value = scalar / 1000
    case "cm": value = scalar / 100
    case "deg": value = scalar * (.pi / 180)
    default: value = scalar
    }
  }

  public init(from decoder: Decoder) throws {
    try self.init(decoder.singleValueContainer().decode(String.self))
  }
  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(input)
  }
}

public struct VariantRequest: Codable, Sendable {
  public let file: String
  public let parameter: String
  public let values: [VariantValue]
  public let views: [LookRequest]

  public init(file: URL, parameter: String, values: [VariantValue], views: [LookRequest]) throws {
    self.file = Session.canonical(file)
    self.parameter = parameter
    self.values = values
    self.views = views
    try validate()
  }

  public func validate() throws {
    guard parameter.utf8.count <= 256 else {
      throw Diagnostic("--param must be at most 256 UTF-8 bytes")
    }
    guard !parameter.isEmpty, !parameter.utf8.contains(0) else {
      throw Diagnostic("Expected --param NAME")
    }
    guard (1...16).contains(values.count) else {
      throw Diagnostic("Specify 1...16 candidates with --values")
    }
    guard (1...4).contains(views.count),
      views.allSatisfy({ $0.file == file && $0.outputPath == nil })
    else { throw Diagnostic("Expected 1...4 views of the same document") }
  }
}

/// Only a fresh private directory identifier crosses the wire. The viewer
/// never writes to a caller-selected path. The CLI publishes the completed run.
public struct VariantReply: Codable, Sendable {
  public let session: UUID
  public let file: String
  public var revision: Int?
  public var displayedRevision: Int?
  public var run: UUID?
  public var error: String?

  public init(_ info: SessionInfo) {
    session = info.session
    file = info.file
  }
}
