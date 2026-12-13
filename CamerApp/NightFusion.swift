import CoreImage
import Foundation

@inline(__always) private func luma32(_ p: UnsafeMutablePointer<Float>) -> Float {
    0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
}

@inline(__always) private func luma16(_ p: UnsafeMutablePointer<Float16>) -> Float {
    0.2126 * Float(p[0]) + 0.7152 * Float(p[1]) + 0.0722 * Float(p[2])
}

/// How noisy one frame is at each brightness, measured from the difference between two frames:
/// most of a scene doesn't change from one frame to the next, so what does change there is noise.
struct NoiseModel {
    /// Standard deviation of one frame's brightness (linear), one entry per stop of brightness.
    private let sigmas: [Float]
    private static let lowestExponent = -24
    static let binCount = 28

    static func bin(_ luma: Float) -> Int {
        // `exponent` is Int.max for infinity, which would overflow below.
        guard luma.isFinite, luma > 1e-7 else { return luma > 1e-7 ? binCount - 1 : 0 }
        return min(max(luma.exponent - lowestExponent, 0), binCount - 1)
    }

    /// `bins[i]` holds absolute brightness differences between two frames for pixels in brightness bin i.
    init(differences bins: [[Float]]) {
        var sigmas = [Float](repeating: -1, count: Self.binCount)
        for i in bins.indices where i < Self.binCount && bins[i].count >= 32 {
            let sorted = bins[i].sorted()
            // Median absolute difference → standard deviation of the difference (×1.4826);
            // one frame has 1/√2 of that.
            sigmas[i] = sorted[sorted.count / 2] * 1.4826 / Float(2).squareRoot()
        }
        if let first = sigmas.firstIndex(where: { $0 >= 0 }) {
            // Brightness levels with too few pixels borrow from their darker neighbour.
            for i in 0..<first { sigmas[i] = sigmas[first] }
            for i in first..<Self.binCount where sigmas[i] < 0 { sigmas[i] = sigmas[i - 1] }
        } else {
            sigmas = Self.typical.sigmas
        }
        // Noise grows with brightness; never let a level be quieter than a darker one.
        for i in 1..<Self.binCount { sigmas[i] = max(sigmas[i], sigmas[i - 1]) }
        self.sigmas = sigmas.map { max($0, 1e-4) }
    }

    private init(sigmas: [Float]) {
        self.sigmas = sigmas
    }

    /// Typical high-ISO noise, for when it can't be measured.
    static let typical = NoiseModel(sigmas: (0..<NoiseModel.binCount).map { (i: Int) -> Float in
        let level = Float(pow(2.0, Double(i + NoiseModel.lowestExponent)) * 1.5)
        return max((0.0004 * level + 1e-6).squareRoot(), Float(1e-4))
    })

    func sigma(_ luma: Float) -> Float {
        sigmas[Self.bin(luma)]
    }
}

/// Merges frames the way phone Night modes do (in the spirit of Google's HDR+ and Apple's Night mode).
///
/// A reference picture is made from the first three frames: for each pixel, the middle one of the
/// three, so a plane or a flash in one of them doesn't count. Every frame is then compared with the
/// reference in small blocks. Where it matches to within its noise it is averaged in, which removes
/// the noise; where it clearly differs because something moved (a person, a car, a plane, a drifting
/// star) the reference is used there instead, so moving things stay sharp rather than smearing or
/// leaving ghosts.
final class FusionMerger {
    /// Writes row `y` of a frame (already lined up) into `row` as linear RGBA floats.
    typealias RowFiller = (_ y: Int, _ row: UnsafeMutablePointer<Float>) -> Void

    let width: Int
    let height: Int
    private(set) var count = 0
    /// Build the reference from three frames. Very large frames use the first one instead, to save memory.
    private let robustReference: Bool

    private var early: [UnsafeMutablePointer<Float16>] = []
    private var reference: UnsafeMutablePointer<Float16>?
    private var referenceIsMedian = false
    private var mean: UnsafeMutablePointer<Float16>?
    private var merged = 0
    private var noise: NoiseModel?
    private let scratch: UnsafeMutablePointer<Float>
    private var replacedTotal: Double = 0
    private var blocksTotal: Double = 0

    /// How far (in units of noise) a block may differ from the reference before it's treated as
    /// movement. Higher averages more; lower freezes more.
    private static let tolerance: Float = 12

    init(width: Int, height: Int, robustReference: Bool) {
        self.width = width
        self.height = height
        self.robustReference = robustReference
        scratch = .allocate(capacity: width * 8)
        scratch.initialize(repeating: 0, count: width * 8)
    }

    deinit {
        scratch.deallocate()
        early.forEach { $0.deallocate() }
        reference?.deallocate()
        mean?.deallocate()
    }

    /// Share of the picture (0–1) where frames were swapped for the reference because something moved.
    var movingShare: Double {
        blocksTotal > 0 ? replacedTotal / blocksTotal : 0
    }

    private var valueCount: Int { width * height * 4 }

    /// Adds one frame.
    func add(_ fill: RowFiller) {
        count += 1
        if robustReference {
            switch count {
            case 1:
                early.append(store(fill))
            case 2:
                noise = estimateNoise(against: early[0], fill)
                early.append(store(fill))
            case 3:
                buildMedianReference(third: fill)
                merge(rows(of: early[0]))
                merge(rows(of: early[1]))
                merge(fill)
                early.forEach { $0.deallocate() }
                early.removeAll()
            default:
                merge(fill)
            }
        } else if count == 1 {
            let first = store(fill)
            reference = first
            let copy = UnsafeMutablePointer<Float16>.allocate(capacity: valueCount)
            copy.initialize(from: first, count: valueCount)
            mean = copy
            merged = 1
        } else {
            if count == 2, let reference { noise = estimateNoise(against: reference, fill) }
            merge(fill)
        }
    }

    /// The merged picture (linear RGBA half floats), or nil if no frames were added. The buffer
    /// belongs to the merger and stays valid while the merger exists.
    func finish() -> UnsafeMutablePointer<Float16>? {
        if !early.isEmpty {
            // Fewer than three frames: the first one is the reference.
            let frames = early
            early.removeAll()
            reference = frames[0]
            referenceIsMedian = false
            for frame in frames { merge(rows(of: frame)) }
            for frame in frames.dropFirst() { frame.deallocate() }
        }
        return mean
    }

    // MARK: - Steps

    private func store(_ fill: RowFiller) -> UnsafeMutablePointer<Float16> {
        let out = UnsafeMutablePointer<Float16>.allocate(capacity: valueCount)
        let rowLength = width * 4
        for y in 0..<height {
            fill(y, scratch)
            let dst = out + y * rowLength
            for i in 0..<rowLength { dst[i] = Float16(scratch[i]) }
        }
        return out
    }

    private func rows(of frame: UnsafeMutablePointer<Float16>) -> RowFiller {
        let rowLength = width * 4
        return { y, row in
            let src = frame + y * rowLength
            for i in 0..<rowLength { row[i] = Float(src[i]) }
        }
    }

    private func estimateNoise(against stored: UnsafeMutablePointer<Float16>, _ fill: RowFiller) -> NoiseModel {
        var bins = [[Float]](repeating: [], count: NoiseModel.binCount)
        let rowLength = width * 4
        var y = 2
        while y < height {
            fill(y, scratch)
            let a = stored + y * rowLength
            var x = 2
            while x < width {
                let la = luma16(a + 4 * x)
                let lb = luma32(scratch + 4 * x)
                bins[NoiseModel.bin((la + lb) * 0.5)].append(abs(la - lb))
                x += 4
            }
            y += 4
        }
        return NoiseModel(differences: bins)
    }

    /// Index (0, 1 or 2) of the middle value of three.
    @inline(__always) private static func medianIndex(_ a: Float, _ b: Float, _ c: Float) -> Int {
        if a < b {
            if b < c { return 1 }
            return a < c ? 2 : 0
        }
        if a < c { return 0 }
        return b < c ? 2 : 1
    }

    private func buildMedianReference(third fill: RowFiller) {
        let ref = UnsafeMutablePointer<Float16>.allocate(capacity: valueCount)
        let rowLength = width * 4
        let first = early[0]
        let second = early[1]
        for y in 0..<height {
            fill(y, scratch)
            let pa = first + y * rowLength
            let pb = second + y * rowLength
            let out = ref + y * rowLength
            for x in 0..<width {
                let i = 4 * x
                switch Self.medianIndex(luma16(pa + i), luma16(pb + i), luma32(scratch + i)) {
                case 0: for c in 0..<4 { out[i + c] = pa[i + c] }
                case 1: for c in 0..<4 { out[i + c] = pb[i + c] }
                default: for c in 0..<4 { out[i + c] = Float16(scratch[i + c]) }
                }
            }
        }
        reference = ref
        referenceIsMedian = true
    }

    /// Folds one frame into the running mean, using the reference wherever the frame differs from it
    /// by clearly more than noise.
    private func merge(_ fill: RowFiller) {
        guard let reference else { return }
        let model = noise ?? NoiseModel.typical
        if mean == nil {
            let buffer = UnsafeMutablePointer<Float16>.allocate(capacity: valueCount)
            buffer.initialize(repeating: 0, count: valueCount)
            mean = buffer
        }
        guard let mean else { return }
        let weight = 1 / Float(merged + 1)
        // Variance of a 2×2 block's average difference in a still scene, in units of one frame's
        // noise: the frame's own plus the reference's (a median of three is a little quieter), over 4.
        let blockVariance: Float = (1 + (referenceIsMedian ? 0.55 : 1)) / 4
        let limit = Self.tolerance * blockVariance
        let rowLength = width * 4
        let rowA = scratch
        let rowB = scratch + rowLength
        var replaced: Double = 0
        var blocks = 0
        var y = 0
        while y < height {
            let hasB = y + 1 < height
            fill(y, rowA)
            if hasB { fill(y + 1, rowB) }
            let fa = rowA
            let fb = hasB ? rowB : rowA
            let ra = reference + y * rowLength
            let rb = hasB ? ra + rowLength : ra
            let oa = mean + y * rowLength
            let ob = hasB ? oa + rowLength : oa
            var x = 0
            while x < width {
                let i0 = 4 * x
                let hasX = x + 1 < width
                let i1 = hasX ? i0 + 4 : i0
                let frameLuma = luma32(fa + i0) + luma32(fa + i1) + luma32(fb + i0) + luma32(fb + i1)
                let referenceLuma = luma16(ra + i0) + luma16(ra + i1) + luma16(rb + i0) + luma16(rb + i1)
                let d = (frameLuma - referenceLuma) * 0.25
                let sigma = model.sigma(referenceLuma * 0.25)
                let d2 = d * d
                // 0 = average this frame in, 1 = use the reference here (something moved).
                let a = d2 / (d2 + limit * sigma * sigma)
                replaced += Double(a)
                blocks += 1
                Self.blend(fa + i0, ra + i0, oa + i0, a, weight)
                if hasX { Self.blend(fa + i1, ra + i1, oa + i1, a, weight) }
                if hasB {
                    Self.blend(fb + i0, rb + i0, ob + i0, a, weight)
                    if hasX { Self.blend(fb + i1, rb + i1, ob + i1, a, weight) }
                }
                x += 2
            }
            y += 2
        }
        merged += 1
        replacedTotal += replaced
        blocksTotal += Double(blocks)
    }

    @inline(__always)
    private static func blend(_ frame: UnsafeMutablePointer<Float>, _ reference: UnsafeMutablePointer<Float16>,
                              _ out: UnsafeMutablePointer<Float16>, _ a: Float, _ weight: Float) {
        for c in 0..<3 {
            let v = frame[c]
            let value = v + a * (Float(reference[c]) - v)
            let m = Float(out[c])
            out[c] = Float16(m + (value - m) * weight)
        }
        out[3] = 1
    }
}

/// Finishes a merged night picture the way the iPhone's Night mode does: a clean black point,
/// automatic brightness that still looks like night, bright lights rolled off instead of blown out,
/// smoothed colour noise, gentle noise reduction and sharpening.
enum NightFusion {
    struct Exposure {
        /// One frame's exposure time and ISO, to judge how dark the scene really was.
        var seconds: Double?
        var iso: Double?
        /// The exposure compensation dial: +1 makes the result a stop brighter.
        var bias: Float = 0
    }

    /// Tones `pixels` (linear RGBA half floats) in place and returns the finished image in linear
    /// light. The image reads from `pixels`, so render it before that memory goes away.
    static func finish(_ pixels: UnsafeMutablePointer<Float16>, width: Int, height: Int,
                       frames: Int, exposure: Exposure) -> (image: CIImage, gain: Float) {
        let count = width * height

        // 1. Measure the picture from a sample of its pixels.
        let step = max(1, count / 250_000)
        var reds: [Float] = []
        var greens: [Float] = []
        var blues: [Float] = []
        var lumas: [Float] = []
        var peaks: [Float] = []
        let expected = count / step + 1
        reds.reserveCapacity(expected)
        greens.reserveCapacity(expected)
        blues.reserveCapacity(expected)
        lumas.reserveCapacity(expected)
        peaks.reserveCapacity(expected)
        var i = 0
        while i < count {
            let p = pixels + 4 * i
            let r = max(0, Float(p[0]))
            let g = max(0, Float(p[1]))
            let b = max(0, Float(p[2]))
            reds.append(r)
            greens.append(g)
            blues.append(b)
            lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            peaks.append(max(r, max(g, b)))
            i += step
        }
        reds.sort()
        greens.sort()
        blues.sort()
        lumas.sort()
        peaks.sort()
        let floor = min(percentile(reds, 0.002), percentile(greens, 0.002), percentile(blues, 0.002))
        let median = percentile(lumas, 0.5)
        // Black point: take away the grey haze the frames' noise floor leaves, but never more than
        // half the middle tone, so a picture of nothing but sky isn't stretched into blotches.
        let black = max(0, min(floor * 0.8, median * 0.5))
        // White point: only RAW frames have highlights above 1 to bring back.
        let white = max(1, percentile(peaks, 0.9995))
        let range = max(white - black, 1e-6)
        let mid = max(median - black, 0) / range
        let target = brightnessTarget(median: median, exposure: exposure)
        // Tone curve y = (g·x + x²) / (1 + g·x): lifts the shadows g times, keeps white at white and
        // rolls bright lights off smoothly. g is chosen so the middle tone lands on the target.
        var gain: Float = 48
        if mid > 1e-5 { gain = (target - mid * mid) / (mid * (1 - target)) }
        gain = min(max(gain, 0.35), 48)

        // 2. Colour noise: a small, blurred copy of the colours, used to recolour each pixel
        //    while keeping its own brightness (so detail stays sharp).
        let factor = 4
        let smallWidth = (width + factor - 1) / factor
        let smallHeight = (height + factor - 1) / factor
        var small = [Float](repeating: 0, count: smallWidth * smallHeight * 3)
        small.withUnsafeMutableBufferPointer { s in
            for sy in 0..<smallHeight {
                let y0 = sy * factor
                let y1 = min(y0 + factor, height)
                for sx in 0..<smallWidth {
                    let x0 = sx * factor
                    let x1 = min(x0 + factor, width)
                    var r: Float = 0
                    var g: Float = 0
                    var b: Float = 0
                    for y in y0..<y1 {
                        var p = pixels + 4 * (y * width + x0)
                        for _ in x0..<x1 {
                            r += max(0, Float(p[0]) - black)
                            g += max(0, Float(p[1]) - black)
                            b += max(0, Float(p[2]) - black)
                            p += 4
                        }
                    }
                    let n = Float((y1 - y0) * (x1 - x0))
                    let o = 3 * (sy * smallWidth + sx)
                    s[o] = r / n
                    s[o + 1] = g / n
                    s[o + 2] = b / n
                }
            }
        }
        blur(&small, width: smallWidth, height: smallHeight)
        blur(&small, width: smallWidth, height: smallHeight)

        // 3. Full resolution: recolour, then the tone curve.
        let chromaStrength: Float = 0.85
        var columns0 = [Int](repeating: 0, count: width)
        var columns1 = [Int](repeating: 0, count: width)
        var columnWeights = [Float](repeating: 0, count: width)
        for x in 0..<width {
            let u = max(0, (Float(x) + 0.5) / Float(factor) - 0.5)
            let c0 = min(Int(u), smallWidth - 1)
            columns0[x] = 3 * c0
            columns1[x] = 3 * min(c0 + 1, smallWidth - 1)
            columnWeights[x] = min(1, u - Float(c0))
        }
        small.withUnsafeBufferPointer { s in
            columns0.withUnsafeBufferPointer { cx0 in
                columns1.withUnsafeBufferPointer { cx1 in
                    columnWeights.withUnsafeBufferPointer { wx in
                        for y in 0..<height {
                            let v = max(0, (Float(y) + 0.5) / Float(factor) - 0.5)
                            let r0 = min(Int(v), smallHeight - 1)
                            let r1 = min(r0 + 1, smallHeight - 1)
                            let fy = min(1, v - Float(r0))
                            let top = 3 * r0 * smallWidth
                            let bottom = 3 * r1 * smallWidth
                            var p = pixels + 4 * y * width
                            for x in 0..<width {
                                let fx = wx[x]
                                let a = top + cx0[x]
                                let b = top + cx1[x]
                                let c = bottom + cx0[x]
                                let d = bottom + cx1[x]
                                var rgb: (Float, Float, Float) = (0, 0, 0)
                                rgb.0 = lerp(lerp(s[a], s[b], fx), lerp(s[c], s[d], fx), fy)
                                rgb.1 = lerp(lerp(s[a + 1], s[b + 1], fx), lerp(s[c + 1], s[d + 1], fx), fy)
                                rgb.2 = lerp(lerp(s[a + 2], s[b + 2], fx), lerp(s[c + 2], s[d + 2], fx), fy)
                                var r = max(0, Float(p[0]) - black)
                                var g = max(0, Float(p[1]) - black)
                                var bl = max(0, Float(p[2]) - black)
                                let smoothLuma = 0.2126 * rgb.0 + 0.7152 * rgb.1 + 0.0722 * rgb.2
                                if smoothLuma > 1e-9 {
                                    let k = (0.2126 * r + 0.7152 * g + 0.0722 * bl) / smoothLuma
                                    // Pixels much brighter than their surroundings (stars, lights) are
                                    // barely part of the smoothed colour; let them keep their own.
                                    let strength = chromaStrength * min(1, 2 / k)
                                    r += strength * (rgb.0 * k - r)
                                    g += strength * (rgb.1 * k - g)
                                    bl += strength * (rgb.2 * k - bl)
                                }
                                p[0] = Float16(curve(r / range, gain))
                                p[1] = Float16(curve(g / range, gain))
                                p[2] = Float16(curve(bl / range, gain))
                                p[3] = 1
                                p += 4
                            }
                        }
                    }
                }
            }
        }

        // 4. Noise reduction, a little local tone mapping, sharpening and colour, done on
        //    gamma-encoded values (what these filters are tuned for).
        let data = Data(bytesNoCopy: pixels, count: count * 8, deallocator: .none)
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let image = CIImage(bitmapData: data, bytesPerRow: width * 8,
                            size: CGSize(width: width, height: height), format: .RGBAh, colorSpace: linear)
        let extent = image.extent
        let noiseLevel = min(max(0.06 / Double(max(frames, 1)).squareRoot() * (Double(gain) / 8).squareRoot(), 0.008), 0.035)
        let finished = image
            .applyingFilter("CILinearToSRGBToneCurve")
            .clampedToExtent()
            .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": noiseLevel, "inputSharpness": 0.6])
            .applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputRadius": 3.0,
                "inputShadowAmount": 0.2,
                "inputHighlightAmount": 0.85,
            ])
            .applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.3])
            .cropped(to: extent)
            .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.12])
            .applyingFilter("CISRGBToneCurveToLinear")
        return (finished, gain)
    }

    /// Where the middle tone should end up (linear). Darker scenes are kept darker, like Night mode:
    /// a dark sky stays dark grey-blue, a lit street at night a bit brighter, twilight brighter still.
    private static func brightnessTarget(median: Float, exposure: Exposure) -> Float {
        var target: Float = 0.04
        if let seconds = exposure.seconds, let iso = exposure.iso, seconds > 0, iso > 0 {
            // The same picture brightness from a longer exposure or a higher ISO means a darker scene.
            let sceneLevel = log10(Double(max(median, 1e-6)) / (seconds * iso / 100))
            let t = min(max((sceneLevel + 4.5) / 5, 0), 1)
            target = Float(0.028 * pow(0.11 / 0.028, t))
        }
        return min(max(target * powf(2, exposure.bias), 0.01), 0.25)
    }

    @inline(__always) private static func curve(_ x: Float, _ gain: Float) -> Float {
        let v = min(max(x, 0), 1)
        return (gain * v + v * v) / (1 + gain * v)
    }

    @inline(__always) private static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
        a + (b - a) * t
    }

    private static func percentile(_ sorted: [Float], _ p: Double) -> Float {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
        return sorted[index]
    }

    /// One pass of a 1-2-1 blur across and then down an interleaved RGB plane.
    private static func blur(_ plane: inout [Float], width: Int, height: Int) {
        var temp = plane
        plane.withUnsafeMutableBufferPointer { p in
            temp.withUnsafeMutableBufferPointer { t in
                for y in 0..<height {
                    let row = y * width
                    for x in 0..<width {
                        let l = 3 * (row + max(x - 1, 0))
                        let m = 3 * (row + x)
                        let r = 3 * (row + min(x + 1, width - 1))
                        for c in 0..<3 {
                            t[m + c] = 0.25 * p[l + c] + 0.5 * p[m + c] + 0.25 * p[r + c]
                        }
                    }
                }
                for y in 0..<height {
                    let up = max(y - 1, 0) * width
                    let row = y * width
                    let down = min(y + 1, height - 1) * width
                    for x in 0..<width {
                        for c in 0..<3 {
                            p[3 * (row + x) + c] = 0.25 * t[3 * (up + x) + c] + 0.5 * t[3 * (row + x) + c]
                                + 0.25 * t[3 * (down + x) + c]
                        }
                    }
                }
            }
        }
    }
}
