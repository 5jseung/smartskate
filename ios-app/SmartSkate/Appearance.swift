import CoreVideo
import Foundation

/// What I look like, as colours.
///
/// A coloured histogram of my upper body: 12 hue bins times 2 saturation bins, plus two bins for
/// greys (black and white clothing has no hue). Jacket colour is the one thing that reliably tells
/// me apart from the other skaters on the ice, and it survives the things that break a tracker:
/// motion blur, turning around, going far away, being behind someone for a second.
///
/// Used twice: to find me again after a loss, and to notice the tracker has quietly walked onto
/// somebody else.
struct AppearanceSignature: Equatable {
    static let hueBins = 12
    static let satBins = 2
    static let greyBins = 2
    static let binCount = hueBins * satBins + greyBins

    var bins: [Float]

    /// 0 = nothing alike, 1 = identical. Histogram intersection, which is cheap and forgiving
    /// about a bit of background sneaking into the crop.
    func similarity(to other: AppearanceSignature) -> Double {
        var sum: Float = 0
        for i in 0..<min(bins.count, other.bins.count) {
            sum += min(bins[i], other.bins[i])
        }
        return Double(sum)
    }

    /// Reads a small BGRA buffer (the torso crop from FramePrep).
    init?(bgra buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 1, height > 1 else { return nil }

        var bins = [Float](repeating: 0, count: Self.binCount)
        var counted: Float = 0
        for row in 0..<height {
            let line = base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self)
            for col in 0..<width {
                let p = line.advanced(by: col * 4)
                let b = Double(p[0]) / 255, g = Double(p[1]) / 255, r = Double(p[2]) / 255
                let (h, s, v) = Self.hsv(r, g, b)
                if v < 0.12 {
                    bins[Self.hueBins * Self.satBins] += 1          // near black
                } else if s < 0.18 {
                    bins[Self.hueBins * Self.satBins + (v > 0.7 ? 1 : 0)] += 1   // white / grey
                } else {
                    let hb = min(Self.hueBins - 1, Int(h * Double(Self.hueBins)))
                    let sb = s > 0.5 ? 1 : 0
                    bins[hb * Self.satBins + sb] += 1
                }
                counted += 1
            }
        }
        guard counted > 0 else { return nil }
        for i in bins.indices { bins[i] /= counted }
        self.bins = bins
    }

    private static func hsv(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxV = max(r, g, b), minV = min(r, g, b)
        let d = maxV - minV
        var h = 0.0
        if d > 0.0001 {
            if maxV == r {
                h = (g - b) / d
                if h < 0 { h += 6 }
            } else if maxV == g {
                h = (b - r) / d + 2
            } else {
                h = (r - g) / d + 4
            }
            h /= 6
        }
        return (h, maxV > 0 ? d / maxV : 0, maxV)
    }
}

/// A few signatures of the same person, from different moments (facing the camera, back turned,
/// arms up). Matching against the best of them beats matching against one.
struct AppearanceBook {
    private(set) var signatures: [AppearanceSignature] = []
    private let limit = 4

    var isEmpty: Bool { signatures.isEmpty }

    mutating func enrol(_ s: AppearanceSignature) {
        signatures = [s]
    }

    /// Keeps a second look at the same person, but only one clearly different from what we have,
    /// so the book doesn't fill up with four copies of the same frame.
    mutating func learn(_ s: AppearanceSignature) {
        guard !signatures.isEmpty else {
            signatures = [s]
            return
        }
        let best = match(s)
        guard best < 0.9 else { return }
        if signatures.count < limit {
            signatures.append(s)
        } else {
            signatures[signatures.count - 1] = s   // keep the enrolled one, replace the newest
        }
    }

    /// 0...1, the best match among the signatures we hold. 0 when nothing is enrolled.
    func match(_ s: AppearanceSignature) -> Double {
        signatures.map { $0.similarity(to: s) }.max() ?? 0
    }

    mutating func clear() { signatures = [] }
}
