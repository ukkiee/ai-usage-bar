import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draws the app icon: two accounts' remaining quota as two filled columns on a
// rounded tile. Writes icon.svg, icon.png (1024 px, for the READMEs) and
// AppIcon.icns (for scripts/bundle.sh) into the folder given as the only
// argument:
//
//   swift scripts/render-icon.swift assets
//
// Coordinates are on a 1024 canvas with y pointing down, as in the SVG, so
// every output comes from the same paths.

let space = CGColorSpace(name: CGColorSpace.sRGB)!

struct Shape {
    let rgb: Int
    let d: String

    var hex: String { String(format: "#%06X", rgb) }

    var color: CGColor {
        let channels = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
        return CGColor(colorSpace: space, components: channels + [1])!
    }

    /// Reads the M, L, C and Z commands this file writes, nothing else.
    func path() -> CGPath {
        var tokens = d.split(whereSeparator: { $0.isWhitespace }).makeIterator()
        func point() -> CGPoint {
            guard let x = tokens.next().flatMap({ Double($0) }),
                  let y = tokens.next().flatMap({ Double($0) }) else {
                preconditionFailure("expected a coordinate pair in " + d)
            }
            return CGPoint(x: x, y: y)
        }
        let path = CGMutablePath()
        while let command = tokens.next() {
            switch command {
            case "M": path.move(to: point())
            case "L": path.addLine(to: point())
            case "C":
                let first = point(), second = point()
                path.addCurve(to: point(), control1: first, control2: second)
            case "Z": path.closeSubpath()
            default: preconditionFailure("unexpected command " + command)
            }
        }
        return path
    }
}

let blue = 0x254797
let track = 0x6481BD
let chalk = 0xF5F3E8

/// The 824 x 824 tile centred on the canvas, continuous-curvature corners.
let tile = Shape(rgb: blue, d: """
    M 328 100 L 696 100
    C 764 100 798 100 836 118 C 866 132 892 158 906 188 C 924 226 924 260 924 328
    L 924 696
    C 924 764 924 798 906 836 C 892 866 866 892 836 906 C 798 924 764 924 696 924
    L 328 924
    C 260 924 226 924 188 906 C 158 892 132 866 118 836 C 100 798 100 764 100 696
    L 100 328
    C 100 260 100 226 118 188 C 132 158 158 132 188 118 C 226 100 260 100 328 100 Z
    """)

/// One column, 192 wide from x, 304 to 720 tall, corners of radius 56 (each
/// handle 31 from its end point). The empty track runs 8 past fillTop under
/// the fill so the two never leave a hairline where they meet.
func column(x: Int, fillTop: Int) -> [Shape] {
    precondition(fillTop >= 360 && fillTop <= 656, "fill edge must clear the corners")
    let r = x + 192
    return [
        Shape(rgb: track, d: """
            M \(x) \(fillTop + 8) L \(x) 360 C \(x) 329 \(x + 25) 304 \(x + 56) 304
            L \(r - 56) 304 C \(r - 25) 304 \(r) 329 \(r) 360 L \(r) \(fillTop + 8) Z
            """),
        Shape(rgb: chalk, d: """
            M \(x) \(fillTop) L \(r) \(fillTop) L \(r) 664
            C \(r) 695 \(r - 25) 720 \(r - 56) 720 L \(x + 56) 720
            C \(x + 25) 720 \(x) 695 \(x) 664 Z
            """),
    ]
}

let shapes = [tile] + column(x: 256, fillTop: 384) + column(x: 576, fillTop: 576)

enum RenderError: Error { case bitmap, image, png }

func render(size: Int) throws -> CGImage {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw RenderError.bitmap
    }
    let scale = CGFloat(size) / 1024
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: scale, y: -scale)
    for shape in shapes {
        context.setFillColor(shape.color)
        context.addPath(shape.path())
        context.fillPath()
    }
    guard let image = context.makeImage() else { throw RenderError.image }
    return image
}

func png(size: Int) throws -> Data {
    let data = NSMutableData()
    guard let out = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
        throw RenderError.png
    }
    CGImageDestinationAddImage(out, try render(size: size), nil)
    guard CGImageDestinationFinalize(out) else { throw RenderError.png }
    return data as Data
}

func bigEndian(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
}

/// The .icns container: "icns" and the file length, then one entry per size,
/// each a four-letter type, the entry length (its 8-byte header included) and
/// a PNG. Written here rather than by iconutil, which rejects valid iconsets
/// on macOS 27.0. Each size is drawn from the paths, not scaled from 1024.
func icns() throws -> Data {
    let entries = [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256),
                   ("ic09", 512), ("ic10", 1024), ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)]
    var body = Data()
    for (type, size) in entries {
        let image = try png(size: size)
        body.append(Data(type.utf8))
        body.append(bigEndian(image.count + 8))
        body.append(image)
    }
    return Data("icns".utf8) + bigEndian(body.count + 8) + body
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift render-icon.swift <output-folder>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

let paths = shapes.map { shape in
    let d = shape.d.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return "  <path fill=\"\(shape.hex)\" d=\"\(d)\"/>"
}
let svg = (["<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">"]
    + paths + ["</svg>", ""]).joined(separator: "\n")
try svg.write(to: folder.appendingPathComponent("icon.svg"), atomically: true, encoding: .utf8)
try png(size: 1024).write(to: folder.appendingPathComponent("icon.png"))
try icns().write(to: folder.appendingPathComponent("AppIcon.icns"))
