import Foundation
import QuarryKit
import QuarryMetal

@main
enum Quarry {
  static let usage = """
    Usage:
      quarry view FILE.{qr,glb} [--frame-mm X,Y,Z,HEIGHT]
      quarry check FILE.{qr,glb}
      quarry sessions
      quarry look [FILE.{qr,glb}] [--frame-mm X,Y,Z,HEIGHT] [--camera current|front|right|top] [--width N] [--height N] [--output FILE.png]
      quarry render FILE.{qr,glb} --output FILE.png [--frame-mm X,Y,Z,HEIGHT] [--width N] [--height N]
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
      case "view" where args.count == 2:
        try Viewer.run(file: file)
      case "view" where args.count == 4 && args[2] == "--frame-mm":
        try Viewer.run(file: file, frame: DetailFrame(args[3]))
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
        var output: URL?
        var frame: DetailFrame?
        var width = 1024
        var height = 768
        var options = args.dropFirst(2).makeIterator()
        while let flag = options.next() {
          guard let value = options.next() else { throw Diagnostic(usage) }
          switch flag {
          case "--output": output = URL(fileURLWithPath: value).standardizedFileURL
          case "--frame-mm": frame = try DetailFrame(value)
          case "--width": width = Int(value) ?? 0
          case "--height": height = Int(value) ?? 0
          default: throw Diagnostic(usage)
          }
        }
        guard let output, output.pathExtension.lowercased() == "png", output != file,
          output.resolvingSymlinksInPath() != file.resolvingSymlinksInPath()
        else {
          throw Diagnostic("Specify a separate PNG file with --output")
        }
        let model = try Model(read(), file: file)
        let renderer = try Renderer()
        let mesh = try DrawMesh(model: model, device: renderer.device)
        var camera = Camera()
        if let frame {
          camera.yaw = 0
          camera.pitch = 0
          camera.frameDetail(frame)
        } else {
          camera.frame(mesh.bounds, aspect: Float(width) / Float(max(height, 1)), padding: 1.08)
        }
        let image = try renderer.capture(mesh, camera: camera, width: width, height: height)
        try Renderer.savePNG(image, to: output)
        print("\(output.path)  \(width)×\(height)  \(model.triangleCount) triangles")
      default: throw Diagnostic(usage)
      }
    } catch let diagnostic as Diagnostic {
      throw Diagnostic("\(file.path):\(diagnostic)")
    }
  }
}
