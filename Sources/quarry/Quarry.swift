import Foundation
import QuarryKit
import QuarryMetal

@main
enum Quarry {
  static let usage = """
    Usage:
      quarry view FILE.{qr,glb} [--reference NAME] [--opacity 0...1] [--contour] [--frame-mm X,Y,Z,HEIGHT]
      quarry check FILE.{qr,glb}
      quarry sessions
      quarry look [FILE.{qr,glb}] [--reference NAME] [--opacity 0...1] [--contour] [--frame-mm X,Y,Z,HEIGHT] [--camera current|front|right|top] [--width N] [--height N] [--output FILE.png]
      quarry render FILE.{qr,glb} --output FILE.png [--reference NAME] [--opacity 0...1] [--contour] [--frame-mm X,Y,Z,HEIGHT] [--width N] [--height N]
    """

  @MainActor static func main() {
    do {
      try run(Array(CommandLine.arguments.dropFirst()))
    } catch {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(1)
    }
  }

  @MainActor static func run(_ args: [String]) throws {
    if args.isEmpty && Bundle.main.bundleURL.pathExtension == "app" {
      try Viewer.run(file: nil)
      return
    }
    if args == ["--help"] || args == ["-h"] {
      print(usage)
      return
    }
    if args == ["sessions"] {
      try printJSON(Session.list())
      return
    }
    if args.first == "look" {
      try look(Array(args.dropFirst()))
      return
    }
    guard args.count >= 2 else { throw Diagnostic(usage) }
    let file = URL(fileURLWithPath: args[1]).standardizedFileURL
    func read() throws -> Data {
      do { return try Data(contentsOf: file) } catch {
        throw Diagnostic(error.localizedDescription)
      }
    }
    do {
      switch args[0] {
      case "view":
        let request = try options("view", file: file, args: args.dropFirst(2))
        try Viewer.run(file: file, request: request)
      case "check" where args.count == 2:
        if file.pathExtension.lowercased() == "glb" {
          let model = try Model(read(), file: file)
          let size = model.bounds.size * 1000
          print(
            "\(file.path): OK  \(model.editVertexCount) edit vertices  \(model.vertexCount) draw vertices  \(model.triangleCount) triangles  \(size.x) × \(size.y) × \(size.z) mm"
          )
          return
        }
        try Model.check(read())
        print("\(file.path): OK")
      case "render":
        let request = try options("render", file: file, args: args.dropFirst(2))
        guard let destination = request.outputPath else {
          throw Diagnostic("Specify a separate PNG file with --output")
        }
        let output = URL(fileURLWithPath: destination)
        let model = try Model(read(), file: file)
        try model.references.validateOutput(output)
        let reference =
          try request.reference.map { try model.references.named($0) } ?? model.references.first
        if reference == nil, request.opacity != nil {
          throw Diagnostic("--opacity requires a reference")
        }
        let (width, height) = try request.dimensions(
          defaultWidth: reference?.image.width ?? request.width ?? 1024,
          defaultHeight: reference?.image.height ?? request.height ?? 768)
        let renderer = try Renderer()
        let mesh = try DrawMesh(model: model, device: renderer.device)
        var camera = Camera()
        var overlay: Overlay?
        if let reference {
          camera.frameReference(reference, aspect: Float(width) / Float(height))
          overlay = try Overlay(reference, device: renderer.device)
          overlay?.contour = request.contour == true
          if let amount = request.opacity { overlay?.opacity = amount }
        } else if request.frameMM != nil {
          camera.yaw = 0
          camera.pitch = 0
        } else {
          camera.frame(mesh.bounds, aspect: Float(width) / Float(height), padding: 1.08)
        }
        if let frame = request.frameMM { camera.frameDetail(frame) }
        let image = try renderer.capture(
          mesh, camera: camera, width: width, height: height, overlay: overlay)
        try Renderer.savePNG(image, to: output)
        print("\(output.path)  \(width)×\(height)  \(model.triangleCount) triangles")
      default: throw Diagnostic(usage)
      }
    } catch let diagnostic as Diagnostic {
      throw Diagnostic("\(file.path):\(diagnostic)")
    }
  }
}
