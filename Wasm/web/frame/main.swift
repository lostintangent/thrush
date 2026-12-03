// Spike tool: plays a recording to a checkpoint, then writes ThrushCore's frame of it and the Metal renderer's
// drawing of the same terminal, so the WebGL page draws exactly what the Mac view draws beside it.
// Usage: WebFrame <capture.json> <checkpoint> <dark|light> <frame.bin> <metal.png>
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
@testable import Thrush
import ThrushCore

struct Capture: Decodable {
    struct Event: Decodable {
        struct Resize: Decodable { let columns: Int; let rows: Int }
        let name: String?
        let bytes: Data?
        let resize: Resize?
        let checkpoint: Bool?
    }
    let columns: Int
    let rows: Int
    let events: [Event]
}

let arguments = CommandLine.arguments
let capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
let theme = arguments[3] == "light" ? TerminalTheme.light : TerminalTheme.dark
var terminal = Terminal(size: .init(columns: capture.columns, rows: capture.rows), palette: theme.palette, cursorColor: theme.cursor)
var reached = false
for event in capture.events {
    if event.checkpoint == true && event.name == arguments[2] { reached = true; break }
    if let resize = event.resize { terminal.resize(to: .init(columns: resize.columns, rows: resize.rows)) }
    if let bytes = event.bytes { _ = terminal.write(Array(bytes)) }
}
precondition(reached, "No checkpoint named \(arguments[2])")

var words: [UInt32] = []
terminal.frame(rowsFromBottom: 0, into: &words)
try words.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: arguments[4]))

// The Metal renderer's drawing, at 2× in a canvas that fits the grid and its padding.
let snapshot = terminal.snapshot()
let metrics = GridMetrics(scale: 2)
let width = Int(metrics.x(snapshot.size.columns) + metrics.x(0)), height = Int(metrics.y(snapshot.size.rows) + metrics.y(0))
let device = MTLCreateSystemDefaultDevice()!
let renderer = try MetalRenderer(device: device, pipeline: try await ShaderPipelines.shared.pipeline(for: device))
let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
descriptor.usage = .renderTarget
descriptor.storageMode = .private
let target = device.makeTexture(descriptor: descriptor)!
let pass = MTLRenderPassDescriptor()
pass.colorAttachments[0].texture = target
pass.colorAttachments[0].loadAction = .clear
pass.colorAttachments[0].storeAction = .store
let background = snapshot.programColors.resolve(.background, palette: theme.palette, cursor: theme.cursor).vector
pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(background.x), green: Double(background.y), blue: Double(background.z), alpha: 1)
let prepared = try renderer.encode(snapshot: snapshot, metrics: metrics, theme: theme, pass: pass)
let memory = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
let blit = prepared.buffer.makeBlitCommandEncoder()!
blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(), sourceSize: MTLSize(width: width, height: height, depth: 1),
          to: memory, destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4)
blit.endEncoding()
prepared.buffer.commit()
await prepared.buffer.completed()
let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                    provider: CGDataProvider(data: Data(bytes: memory.contents(), count: width * height * 4) as CFData)!,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[5]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
precondition(CGImageDestinationFinalize(destination))
print("\(snapshot.size.columns)×\(snapshot.size.rows): frame \(words.count * 4) bytes, Metal \(width)×\(height)")
