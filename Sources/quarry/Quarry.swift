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
      quarry variants [FILE.qr] --param NAME --values V1,V2,... [--reference NAME,... | --camera ANGLE,...] [--opacity 0...1] [--contour] [--frame-mm X,Y,Z,HEIGHT] [--grid on|off] [--width N] [--height N] [--output DIR] [--standalone]
      quarry look [FILE.{qr,glb}] [--reference NAME] [--opacity 0...1] [--contour] [--frame-mm X,Y,Z,HEIGHT] [--camera current|front|right|top] [--grid on|off] [--width N] [--height N] [--output FILE.png]
      quarry render FILE.{qr,glb} --output FILE.png [--reference NAME] [--opacity 0...1] [--contour] [--frame-mm X,Y,Z,HEIGHT] [--camera current|front|right|top] [--grid on|off] [--width N] [--height N]
    """

  @MainActor static func main() async {
    do {
      let args = Array(CommandLine.arguments.dropFirst())
      if args.first == "variants" {
        try await variants(args.dropFirst())
      } else {
        try await run(args)
      }
    } catch {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(1)
    }
  }

  @MainActor static func run(_ args: [String]) async throws {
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
    let file = URL(fileURLWithPath: args[1]).standardizedFileURL.resolvingSymlinksInPath()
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
        let scene = try CaptureScene.standalone(model, requests: [request])
        let view = try scene.prepare(request)
        let (width, height) = (view.settings.width, view.settings.height)
        let mesh = try DrawMesh(model: model, device: scene.renderer.device)
        let image = try await view.image(mesh, renderer: scene.renderer)
        try Renderer.savePNG(image, to: output)
        print("\(output.path)  \(width)×\(height)  \(model.triangleCount) triangles")
      default: throw Diagnostic(usage)
      }
    } catch let diagnostic as Diagnostic {
      throw Diagnostic("\(file.path):\(diagnostic)")
    }
  }
}
