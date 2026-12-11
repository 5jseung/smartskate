import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
import Metal

/// Gets camera frames ready for Vision.
///
/// Two jobs, both on the GPU in one pass:
///   * turn the frame upright (the camera hands us sideways frames; see CameraRecorder)
///   * cut out a piece of it and scale that piece to a small fixed size
///
/// Why bother: a 4K frame is far too big to run pose detection on 30 times a second, but simply
/// shrinking the whole frame leaves a skater 25 m away about 30 pixels tall, which no detector
/// can read. Cutting out the part where the skater was and scaling only that keeps them big.
///
/// Crop rectangles coming in are normalized 0...1 against the UPRIGHT picture, top-left origin,
/// the same coordinates the rest of the app uses. The buffer coming out is BGRA and already
/// upright, so Vision gets orientation `.up` and every result lands in the same coordinates.
final class FramePrep {
    private let context: CIContext
    private var pools: [String: CVPixelBufferPool] = [:]

    /// Size of the upright picture in pixels. Zero until the first frame has been through.
    private(set) var uprightSize: CGSize = .zero

    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            context = CIContext(options: [.cacheIntermediates: false])
        }
    }

    /// Works out the upright picture size from the buffer alone, without rendering anything, so
    /// crops and the preview overlay are right from the very first frame.
    func prime(_ source: CVPixelBuffer, orientation o: CGImagePropertyOrientation) {
        let w = CGFloat(CVPixelBufferGetWidth(source)), h = CGFloat(CVPixelBufferGetHeight(source))
        let sideways = (o == .left || o == .right || o == .leftMirrored || o == .rightMirrored)
        uprightSize = sideways ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// `crop` is normalized, top-left origin, against the upright picture.
    /// `size` is the pixel size of the result; give it the same shape as the crop or it stretches.
    func render(_ source: CVPixelBuffer, crop: CGRect,
                orientation: CGImagePropertyOrientation, size: CGSize) -> CVPixelBuffer? {
        var image = CIImage(cvPixelBuffer: source).oriented(orientation)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        image = image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
        uprightSize = CGSize(width: extent.width, height: extent.height)

        // normalized top-left -> Core Image pixels (bottom-left origin)
        let full = CGRect(x: 0, y: 0, width: extent.width, height: extent.height)
        let wanted = CGRect(x: crop.minX * extent.width,
                            y: (1 - crop.maxY) * extent.height,
                            width: crop.width * extent.width,
                            height: crop.height * extent.height)
        let box = wanted.intersection(full).integral
        guard box.width >= 16, box.height >= 16 else { return nil }

        let piece = image.cropped(to: box)
            .transformed(by: .init(translationX: -box.minX, y: -box.minY))
            .transformed(by: .init(scaleX: size.width / box.width, y: size.height / box.height))

        guard let out = buffer(width: Int(size.width), height: Int(size.height)) else { return nil }
        context.render(piece, to: out)
        return out
    }

    /// Where a crop actually ended up, as a normalized top-left rect. The asked-for crop gets
    /// clamped to the edges of the picture and rounded to whole pixels, and results have to be
    /// mapped back through the rectangle that was really used, not the one we asked for.
    func settled(crop: CGRect) -> CGRect {
        guard uprightSize.width > 0, uprightSize.height > 0 else { return crop }
        let w = uprightSize.width, h = uprightSize.height
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let wanted = CGRect(x: crop.minX * w, y: (1 - crop.maxY) * h,
                            width: crop.width * w, height: crop.height * h)
        let box = wanted.intersection(full).integral
        return CGRect(x: box.minX / w, y: 1 - box.maxY / h, width: box.width / w, height: box.height / h)
    }

    private func buffer(width: Int, height: Int) -> CVPixelBuffer? {
        let key = "\(width)x\(height)"
        if pools[key] == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
            ]
            var pool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool) == kCVReturnSuccess,
                  let pool else { return nil }
            pools[key] = pool
        }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pools[key]!, &out) == kCVReturnSuccess else { return nil }
        return out
    }
}
