import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum StackMode: String, CaseIterable, Identifiable, Codable {
    case longExposure = "Long exposure"
    case average = "Average"
    case brightest = "Brightest"
    case nightFusion = "Night fusion"
    case rawFrames = "RAW frames"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .longExposure: return "LONG"
        case .average: return "AVG"
        case .brightest: return "MAX"
        case .nightFusion: return "NIGHT"
        case .rawFrames: return "RAW"
        }
    }

    var explanation: String {
        switch self {
        case .longExposure:
            return "Adds the light from every frame, like a real long exposure. Use for dark scenes, light trails and smooth water."
        case .average:
            return "Averages the frames. Same brightness as one frame but far less noise. Best for aurora and the Milky Way."
        case .brightest:
            return "Keeps the brightest value of each pixel. Use for star trails, lightning and fireworks."
        case .nightFusion:
            return "Works like the iPhone's Night mode: merges the frames, keeps anything that moves (people, cars, planes, drifting stars) sharp instead of smeared, removes noise, then sets the brightness itself and tames bright lights. Saved as a 10-bit HEIF. Use a tripod. Not for lightning: flashes are removed like other movement, so use MAX."
        case .rawFrames:
            return "Saves every frame as a full-resolution RAW photo (48 MP ProRAW on Pro iPhones) instead of combining them. Stack them later in an astro app such as Sequator, Siril or Starry Landscape Stacker for the highest-quality stars. Small gaps between frames."
        }
    }
}

/// A read-only view of a locked BGRA pixel buffer.
struct FrameView {
    let base: UnsafePointer<UInt8>
    let width: Int
    let height: Int
    let bytesPerRow: Int
}

/// Combines video frames into one image. Works in linear light so adding frames
/// behaves like collecting light on a sensor for longer.
final class Stacker {
    let mode: StackMode
    private(set) var count = 0
    private var accumulator: UnsafeMutablePointer<Float>?
    private var width = 0
    private var height = 0

    private static let toLinear: [Float] = (0..<256).map { i in
        let c = Float(i) / 255
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    private static let fromLinear: [UInt8] = (0..<4096).map { i in
        let l = Float(i) / 4095
        let c = l <= 0.0031308 ? l * 12.92 : 1.055 * powf(l, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (c * 255).rounded())))
    }

    init(mode: StackMode) {
        self.mode = mode
    }

    deinit {
        accumulator?.deallocate()
    }

    /// Frames bigger than this are halved in each direction (2×2 average) so a stack never needs
    /// more than ~200 MB of memory.
    private static let maxPixels = 16_000_000
    private var step = 1
    private var sourceWidth = 0
    private var sourceHeight = 0

    /// Night fusion merges frames its own way (see `FusionMerger`).
    private var fusion: FusionMerger?

    /// Adds a frame. `shift` says where the picture moved to in this frame (see `Alignment.shift`),
    /// so it can be put back in line with the first frame.
    func add(_ frame: FrameView, shift: (dx: Int, dy: Int) = (0, 0)) {
        if mode == .nightFusion {
            addToFusion(frame, shift: shift)
            return
        }
        if accumulator == nil {
            sourceWidth = frame.width
            sourceHeight = frame.height
            step = frame.width * frame.height > Self.maxPixels ? 2 : 1
            width = frame.width / step
            height = frame.height / step
            let size = width * height * 4
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: size)
            buffer.initialize(repeating: 0, count: size)
            accumulator = buffer
        }
        guard let acc = accumulator, frame.width == sourceWidth, frame.height == sourceHeight else { return }

        let rowLength = width * 4
        let brightest = mode == .brightest
        let lastX = frame.width - step
        let lastY = frame.height - step
        Self.toLinear.withUnsafeBufferPointer { lut in
            for y in 0..<height {
                let dst = acc + y * rowLength
                // Source row, moved by the shift and kept inside the frame (edges repeat).
                let sy = min(max(step * y + shift.dy, 0), lastY)
                let top = frame.base + sy * frame.bytesPerRow
                if step == 1 && shift.dx == 0 {
                    if brightest {
                        for i in 0..<rowLength {
                            let v = lut[Int(top[i])]
                            if v > dst[i] { dst[i] = v }
                        }
                    } else {
                        for i in 0..<rowLength {
                            dst[i] += lut[Int(top[i])]
                        }
                    }
                } else if step == 1 {
                    for x in 0..<width {
                        let s = top + 4 * min(max(x + shift.dx, 0), lastX)
                        let d = dst + 4 * x
                        for c in 0..<4 {
                            let v = lut[Int(s[c])]
                            if brightest {
                                if v > d[c] { d[c] = v }
                            } else {
                                d[c] += v
                            }
                        }
                    }
                } else {
                    let bottom = top + frame.bytesPerRow
                    for x in 0..<width {
                        let sx = 4 * min(max(2 * x + shift.dx, 0), lastX)
                        for c in 0..<4 {
                            let v = (lut[Int(top[sx + c])] + lut[Int(top[sx + 4 + c])]
                                     + lut[Int(bottom[sx + c])] + lut[Int(bottom[sx + 4 + c])]) * 0.25
                            let i = 4 * x + c
                            if brightest {
                                if v > dst[i] { dst[i] = v }
                            } else {
                                dst[i] += v
                            }
                        }
                    }
                }
            }
        }
        count += 1
    }

    private func addToFusion(_ frame: FrameView, shift: (dx: Int, dy: Int)) {
        if fusion == nil {
            sourceWidth = frame.width
            sourceHeight = frame.height
            fusion = FusionMerger(width: frame.width, height: frame.height,
                                  robustReference: frame.width * frame.height <= 20_000_000)
        }
        guard let fusion, frame.width == sourceWidth, frame.height == sourceHeight else { return }
        let width = frame.width
        let lastX = frame.width - 1
        let lastY = frame.height - 1
        Self.toLinear.withUnsafeBufferPointer { lut in
            fusion.add { y, row in
                let source = frame.base + min(max(y + shift.dy, 0), lastY) * frame.bytesPerRow
                for x in 0..<width {
                    // Frames are BGRA; the merger works in RGBA.
                    let p = source + 4 * min(max(x + shift.dx, 0), lastX)
                    let d = row + 4 * x
                    d[0] = lut[Int(p[2])]
                    d[1] = lut[Int(p[1])]
                    d[2] = lut[Int(p[0])]
                    d[3] = 1
                }
            }
        }
        count += 1
    }

    /// Share of the picture (0–1) where Night fusion saw movement and kept it sharp.
    var movingShare: Double { fusion?.movingShare ?? 0 }

    /// Night fusion: finished like the iPhone's Night mode and saved as a 10-bit HEIF. The pixels are
    /// turned upright, so the result doesn't depend on an orientation tag.
    private func makeNightFusion(properties: (_ width: Int, _ height: Int) -> [String: Any]) -> Data? {
        guard let fusion, count > 0, let merged = fusion.finish() else { return nil }
        var metadata = properties(fusion.width, fusion.height)
        var exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let total = exif[kCGImagePropertyExifExposureTime as String] as? Double
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first
        let bias = exif[kCGImagePropertyExifExposureBiasValue as String] as? Double
        let exposure = NightFusion.Exposure(seconds: total.map { $0 / Double(count) },
                                            iso: iso.map { Double($0) },
                                            bias: Float(bias ?? 0))
        var image = NightFusion.finish(merged, width: fusion.width, height: fusion.height,
                                       frames: count, exposure: exposure).image
        let orientationValue = (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        image = image.oriented(CGImagePropertyOrientation(rawValue: orientationValue) ?? .up)
        metadata[kCGImagePropertyOrientation as String] = 1
        exif[kCGImagePropertyExifPixelXDimension as String] = Int(image.extent.width.rounded())
        exif[kCGImagePropertyExifPixelYDimension as String] = Int(image.extent.height.rounded())
        metadata[kCGImagePropertyExifDictionary as String] = exif
        if var tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            metadata[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        // Core Image renders on the GPU, which iOS refuses to background apps: if the shot finished
        // after the user left, the merged picture waits here and is finished on return.
        ForegroundGate.shared.waitUntilForeground()
        return try? context.heif10Representation(of: image.settingProperties(metadata), colorSpace: p3,
                                                 options: [quality: 0.9])
    }

    /// Encodes the stack as a HEIF image. `properties` receives the pixel size and returns the metadata to embed.
    func makeHEIF(properties: (_ width: Int, _ height: Int) -> [String: Any]) -> Data? {
        if mode == .nightFusion { return makeNightFusion(properties: properties) }
        guard let acc = accumulator, count > 0 else { return nil }
        let scale: Float = mode == .average ? 1 / Float(count) : 1
        let pixelCount = width * height
        var pixels = [UInt8](repeating: 255, count: pixelCount * 4)

        // Adding frames also adds up every frame's dark level and noise floor, which turns a black
        // night sky into gray-green haze. Measure that floor (the darkest 1 % of each colour) and
        // take back all but one frame's worth, using the darkest colour so black stays neutral.
        var offsets: [Float] = [0, 0, 0]
        if mode == .longExposure && count > 1 {
            var floors: [Float] = [0, 0, 0]
            let step = max(1, pixelCount / 50_000)
            for c in 0..<3 {
                var samples: [Float] = []
                samples.reserveCapacity(pixelCount / step + 1)
                var p = 0
                while p < pixelCount {
                    samples.append(acc[p * 4 + c])
                    p += step
                }
                samples.sort()
                floors[c] = samples[samples.count / 100]
            }
            let black = (floors.min() ?? 0) / Float(count)
            offsets = floors.map { max(0, $0 - black) }
        }

        Self.fromLinear.withUnsafeBufferPointer { lut in
            pixels.withUnsafeMutableBufferPointer { out in
                for p in 0..<pixelCount {
                    let i = p * 4
                    for c in 0..<3 {
                        let v = min(max(acc[i + c] * scale - offsets[c], 0), 1)
                        out[i + c] = lut[Int(v * 4095)]
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bitsPerPixel: 32,
                                  bytesPerRow: width * 4,
                                  space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                      | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: provider,
                                  decode: nil,
                                  shouldInterpolate: false,
                                  intent: .defaultIntent)
        else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties(width, height) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
