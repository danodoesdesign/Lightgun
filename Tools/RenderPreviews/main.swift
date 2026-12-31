import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Compose the simulator's offscreen frames on a transparent README
/// canvas, a square tile or a light studio background. No screen capture.
struct Canvas {
    var width: Int
    var height: Int
    var inset: CGFloat
    var radius: CGFloat
    var transparent = false
    var shadow = true

    static let sizes: [String: Canvas] = [
        "hero": .init(width: 1472, height: 828, inset: 72, radius: 18, transparent: true, shadow: false),
        "tile": .init(width: 800, height: 800, inset: 54, radius: 19, transparent: true),
        "social": .init(width: 1280, height: 640, inset: 51, radius: 14),
        "og": .init(width: 1200, height: 630, inset: 52, radius: 13),
        "wide": .init(width: 1920, height: 1200, inset: 108, radius: 28),
        "panel": .init(width: 2160, height: 1620, inset: 107, radius: 33),
        "inspector": .init(width: 1920, height: 1400, inset: 104, radius: 29)
    ]

    func draw(_ images: [CGImage]) throws -> CGImage {
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        let w = CGFloat(width), h = CGFloat(height)
        if !transparent {
            let colors = [CGColor(srgbRed: 0.98, green: 0.98, blue: 0.986, alpha: 1),
                          CGColor(srgbRed: 0.839, green: 0.863, blue: 0.891, alpha: 1)]
            let background = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
            c.drawLinearGradient(background, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
        }
        guard let first = images.first, images.allSatisfy({ $0.width == first.width }),
              let maxHeight = images.map(\.height).max() else { throw CocoaError(.fileReadCorruptFile) }
        let gap: CGFloat = 30
        let count = CGFloat(images.count)
        let room = (w - 2 * inset - (count - 1) * gap) / count
        let k = min(room / CGFloat(first.width), (h - 2 * inset) / CGFloat(maxHeight))
        let iw = (CGFloat(first.width) * k / 2).rounded() * 2
        let x = (w - count * iw - (count - 1) * gap) / 2
        let top = h / 2 + (CGFloat(maxHeight) * k / 2).rounded()
        for (index, image) in images.enumerated() {
            let ih = (CGFloat(image.height) * k / 2).rounded() * 2
            let box = CGRect(x: x + CGFloat(index) * (iw + gap), y: (top - ih).rounded(), width: iw, height: ih)
            drawPanel(image, in: box, on: c)
        }
        guard let result = c.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    private func drawPanel(_ image: CGImage, in box: CGRect, on c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        let h = CGFloat(height)
        let outline = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if shadow {
            for (y, blur, opacity) in [(0.015, 0.039, 0.16), (0.004, 0.010, 0.14)] {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -h*y), blur: h*blur,
                            color: CGColor(srgbRed: 0.03, green: 0.05, blue: 0.10, alpha: opacity))
                c.addPath(outline)
                c.setFillColor(CGColor(gray: 0.4, alpha: 1))
                c.fillPath()
                c.restoreGState()
            }
        }
        c.addPath(outline)
        c.clip()
        c.interpolationQuality = .high
        c.draw(image, in: box)
    }
}

func render() throws {
    let args = CommandLine.arguments
    guard (4...5).contains(args.count), let canvas = Canvas.sizes[args[1]] else {
        FileHandle.standardError.write(Data("Usage: render <hero|tile|social|og|wide|panel|inspector> <frames> <output> [frame number]\n".utf8))
        exit(2)
    }
    let input = URL(fileURLWithPath: args[2], isDirectory: true)
    let output = URL(fileURLWithPath: args[3], isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    let selected: [[URL]]
    if args[1] == "social" {
        // Show zero, one and two devices at the same scale, as they appear in the menu.
        selected = [["menuIdle/0000.png", "menuSolo/0000.png", "menu/0061.png"].map { input.appendingPathComponent($0) }]
    } else {
        let frames = try fm.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" && Int($0.deletingPathExtension().lastPathComponent) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let chosen = args.count == 5
            ? frames.filter { Int($0.deletingPathExtension().lastPathComponent) == Int(args[4]) }
            : frames
        selected = chosen.map { [$0] }
    }
    guard !selected.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
    for frames in selected {
        try autoreleasepool {
            let images = try frames.map { frame -> CGImage in
                guard let source = CGImageSourceCreateWithURL(frame as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { throw CocoaError(.fileReadCorruptFile) }
                return image
            }
            let url = output.appendingPathComponent(frames[0].lastPathComponent)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(dest, try canvas.draw(images), nil)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
    print("Rendered \(selected.count) \(args[1]) frame(s)")
}

do {
    try render()
} catch {
    FileHandle.standardError.write(Data("Couldn’t render the preview. \(error.localizedDescription)\n".utf8))
    exit(1)
}
