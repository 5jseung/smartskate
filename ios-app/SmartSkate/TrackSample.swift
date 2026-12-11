import CoreGraphics
import Foundation

/// What the tracker saw in one frame, saved about 30 times a second while recording.
///
/// Everything is normalized 0...1 against the camera picture, with the origin at the TOP-left
/// (same as SwiftUI), so y grows downward: a smaller y means higher up in the picture.
///
/// Only the box is here for old sessions. New ones also keep a few joints, which is what
/// AutoMarker uses: a box bottom moves whenever a leg moves, an ankle doesn't.
struct TrackSample: Codable, Hashable {
    var t: Double              // video time
    var x: Double              // box, top-left corner
    var y: Double
    var w: Double
    var h: Double
    var p: Pose?               // joints (nil before this was added, or when Vision wasn't sure)

    var box: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    var centreX: Double { x + w / 2 }
}

/// One joint. c = how sure Vision was (0...1).
struct PosePoint: Codable, Hashable {
    var x: Double
    var y: Double
    var c: Double

    /// Joints Vision is unsure about are worse than no joint at all.
    var sure: Bool { c >= 0.3 }
    var point: CGPoint { CGPoint(x: x, y: y) }
}

/// The joints worth keeping: shoulders, hips, ankles and the neck.
/// Short names because these are written 30 times a second into the session file.
struct Pose: Codable, Hashable {
    var sl: PosePoint?   // left shoulder
    var sr: PosePoint?   // right shoulder
    var hl: PosePoint?   // left hip
    var hr: PosePoint?   // right hip
    var al: PosePoint?   // left ankle
    var ar: PosePoint?   // right ankle
    var nk: PosePoint?   // neck

    // MARK: Things the rest of the app asks for

    private func mid(_ a: PosePoint?, _ b: PosePoint?) -> CGPoint? {
        switch (a?.sure == true ? a : nil, b?.sure == true ? b : nil) {
        case let (l?, r?): return CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
        case let (l?, nil): return l.point
        case let (nil, r?): return r.point
        default: return nil
        }
    }

    var shoulder: CGPoint? { mid(sl, sr) }
    var hip: CGPoint? { mid(hl, hr) }

    /// The lowest ankle: where the ice is under me right now.
    var feetY: Double? {
        let ys = [al, ar].compactMap { $0?.sure == true ? $0!.y : nil }
        return ys.max()
    }

    /// Shoulders down to the ice, in picture units. Everything else is measured against this,
    /// so standing 5 m or 25 m from the camera gives the same numbers.
    var scale: Double? {
        guard let s = shoulder, let f = feetY, f > s.y else { return nil }
        return f - s.y
    }

    /// How wide the shoulders look, with a sign: it flips every half turn, which is what
    /// makes spins countable.
    var shoulderSpan: Double? {
        guard let l = sl, let r = sr, l.sure, r.sure else { return nil }
        return r.x - l.x
    }

    var hipSpan: Double? {
        guard let l = hl, let r = hr, l.sure, r.sure else { return nil }
        return r.x - l.x
    }

    /// True when there's enough here to measure a jump or a fall.
    var usable: Bool { shoulder != nil && feetY != nil && scale != nil }
}

/// Box positions and joints saved while recording.
/// Used for the "kept in the middle" score and for auto-marking.
final class TrackLog {
    private(set) var samples: [TrackSample] = []

    func reset() { samples = [] }

    func add(_ box: CGRect, pose: Pose?, at t: Double) {
        samples.append(TrackSample(t: round4(t), x: round4(box.minX), y: round4(box.minY),
                                   w: round4(box.width), h: round4(box.height), pose: pose))
    }

    /// Four decimals is finer than a pixel at 4K and keeps the session file small.
    private func round4(_ v: CGFloat) -> Double { (Double(v) * 10000).rounded() / 10000 }
}

extension TrackSample {
    init(t: Double, x: Double, y: Double, w: Double, h: Double, pose: Pose?) {
        self.init(t: t, x: x, y: y, w: w, h: h, p: pose?.rounded())
    }
}

extension Pose {
    /// Same rounding as the box, applied to every joint.
    func rounded() -> Pose {
        func r(_ p: PosePoint?) -> PosePoint? {
            guard let p else { return nil }
            return PosePoint(x: (p.x * 10000).rounded() / 10000,
                             y: (p.y * 10000).rounded() / 10000,
                             c: (p.c * 100).rounded() / 100)
        }
        return Pose(sl: r(sl), sr: r(sr), hl: r(hl), hr: r(hr), al: r(al), ar: r(ar), nk: r(nk))
    }
}

/// (seconds the skater was tracked, fraction of that time they were in the middle 40% of the picture)
func trackingScore(of track: [TrackSample]) -> (tracked: Double, centred: Double)? {
    guard track.count > 1 else { return nil }
    var tracked = 0.0, centred = 0.0
    for (a, b) in zip(track, track.dropFirst()) {
        let gap = b.t - a.t
        guard gap > 0, gap < 0.5 else { continue }   // a bigger gap means we lost them in between
        tracked += gap
        if abs(a.centreX - 0.5) <= 0.2 { centred += gap }
    }
    guard tracked > 0 else { return nil }
    return (tracked, centred / tracked)
}
