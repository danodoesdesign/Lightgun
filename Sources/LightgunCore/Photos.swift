import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One camera picture, the right way up, with what was found in it.
public struct CameraPicture: Sendable {
    public var width: Int, height: Int, luma: Data
    /// Blue and red in turn, one pair for each four pixels. Nil if there's only brightness.
    public var colour: Data?
    public var reading: AimReading, time: Double

    /// Copies it from the camera's memory, turned over if the camera is mounted upside down.
    init(_ y: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, colour c: UnsafePointer<UInt8>?, colourStride: Int, upsideDown: Bool, reading: AimReading, time: Double) {
        self.width = width; self.height = height; self.reading = reading; self.time = time
        luma = Self.copy(y, 1, width, height, stride, upsideDown)
        colour = c.map { Self.copy($0, 2, width / 2, height / 2, colourStride, upsideDown) }
    }
    /// `size`: the bytes in each pixel, which stay in order when the picture is turned over.
    private static func copy(_ from: UnsafePointer<UInt8>, _ size: Int, _ w: Int, _ h: Int, _ stride: Int, _ over: Bool) -> Data {
        var d = Data(count: w * h * size)
        d.withUnsafeMutableBytes { raw in
            guard let to = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<h {
                let row = from + (over ? h - 1 - y : y) * stride, o = to + y * w * size
                if !over { memcpy(o, row, w * size) } else if size == 1 { for x in 0..<w { o[x] = row[w - 1 - x] } }
                else { for x in 0..<w { o[2 * x] = row[2 * (w - 1 - x)]; o[2 * x + 1] = row[2 * (w - 1 - x) + 1] } }
            }
        }
        return d
    }

    /// How much fine detail there is. A shaken picture has less than a steady one of the same thing.
    var sharpness: Double {
        luma.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self); var sum = 0
            for y in stride(from: 4, to: height - 4, by: 4) {
                for x in stride(from: 4, to: width - 4, by: 2) {
                    let i = y * width + x, a = Int(p[i + 2]) - Int(p[i]), b = Int(p[i + 2 * width]) - Int(p[i]); sum += a * a + b * b
                }
            }
            return Double(sum)
        }
    }

    private static let toRGB: vImage_YpCbCrToARGB = {
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 1), info = vImage_YpCbCrToARGB()
        vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_601_4, &range, &info, kvImage420Yp8_CbCr8, kvImageARGB8888, vImage_Flags(kvImageNoFlags))
        return info
    }()
    /// As a picture to show or save, in colour if there is any.
    public var image: CGImage? {
        guard var colour else {
            return CGDataProvider(data: luma as CFData).flatMap {
                CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: [], provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
        }
        var y = luma, out = Data(count: width * height * 4), info = Self.toRGB
        let worked = y.withUnsafeMutableBytes { y in colour.withUnsafeMutableBytes { c in out.withUnsafeMutableBytes { o in
            var a = vImage_Buffer(data: y.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
            var b = vImage_Buffer(data: c.baseAddress, height: vImagePixelCount(height / 2), width: vImagePixelCount(width / 2), rowBytes: width)
            var d = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
            return vImageConvert_420Yp8_CbCr8ToARGB8888(&a, &b, &d, &info, nil, 255, vImage_Flags(kvImageDoNotTile)) == kvImageNoError
        } } }
        guard worked, let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: out as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// The last few camera pictures. Pulling the trigger jerks the gun, so a photo is one from just before.
struct PhotoRoll {
    private var all: [CameraPicture] = []
    var isEmpty: Bool { all.isEmpty }
    var newest: CameraPicture? { all.last }
    mutating func add(_ p: CameraPicture) { all.append(p); if all.count > 12 { all.removeFirst() } }
    /// The sharpest from the last sixth of a second before `time`, or the newest if there are none.
    func best(at time: Double) -> CameraPicture? {
        let near = all.reversed().filter { (0...0.16).contains(time - $0.time) }.map { (picture: $0, detail: $0.sharpness) }
        return near.max { $0.detail < $1.detail }?.picture ?? newest
    }
}

/// The folder photos are saved in.
public struct PhotoAlbum: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// Saves a photo as a JPEG named after the gun and the time, and says where. Never replaces another.
    public func save(_ image: CGImage, gun: String, camera: String, at date: Date = .now) throws -> URL {
        func stamp(_ f: Date.FormatString) -> String { date.formatted(Date.VerbatimFormatStyle(format: f, timeZone: .current, calendar: Calendar(identifier: .gregorian))) }
        let taken = stamp("\(year: .defaultDigits):\(month: .twoDigits):\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)")
        let about: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: camera, kCGImagePropertyTIFFSoftware: "Lightgun", kCGImagePropertyTIFFDateTime: taken]]
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CameraProblem("The picture couldn’t be made.") }
        CGImageDestinationAddImage(out, image, about as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw CameraProblem("The picture couldn’t be made.") }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.fileName(gun) + stamp(" \(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)")
        for n in 1... {
            let file = folder.appendingPathComponent(n == 1 ? name + ".jpg" : "\(name) \(n).jpg")
            do { try data.write(to: file, options: .withoutOverwriting); return file }
            catch CocoaError.fileWriteFileExists { continue }
        }
        throw CameraProblem("The picture couldn’t be saved.")
    }
    /// A gun's name as part of a file's name.
    public static func fileName(_ gun: String) -> String {
        let s = gun.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines).union(.controlCharacters)).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return s.isEmpty || s.hasPrefix(".") ? "Gun" + s : String(s.prefix(80))
    }
}
