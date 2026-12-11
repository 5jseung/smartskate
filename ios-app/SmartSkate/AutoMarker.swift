import CoreGraphics
import Foundation

/// Finds "something happened here" moments in the tracking log, so the review opens on the few
/// seconds worth watching instead of twenty minutes of skating.
/// It only says jump / spin / fall as a hint. Which element it was, I label myself.
///
/// Everything is measured against my shoulder-to-ice distance in the picture, so standing 5 m or
/// 25 m from the camera gives the same numbers. Horizontal position is never used: the camera is
/// panning, so sideways movement in the picture says as much about the stand as about me.
///
///   jump = ankles AND hips rise together, then come back down within about a second.
///          Both matter: ankles alone rise on every spiral and leg lift.
///   spin = my shoulders keep turning past the camera (the shoulder line narrows, flips, widens)
///          faster than about one turn a second, while I stay in one place.
///   fall = hips come down near the ice and stay there, with the turning stopped.
///
/// Sessions recorded before joints were saved fall back to the old box-shape guesses, which are
/// much rougher — see the `box...` functions at the bottom.
///
/// The numbers in `Tuning` are first guesses. `tools/tune.sh` scores them against the moments I
/// marked by hand with the remote, so they can be fixed at home instead of at the rink.
enum AutoMarker {
    struct Found {
        var time: Double
        var start: Double
        var end: Double
        var hint: String
    }

    struct Tuning {
        // Jumps
        var jumpRise = 0.17          // ankles come up by 17% of shoulder-to-ice
        var jumpHipRise = 0.07       // ...and the hips come up too, or it's only a leg lift
        var jumpLanded = 0.07        // back under 7% = on the ice again
        var jumpMinAir = 0.18        // seconds
        var jumpMaxAir = 1.3

        // Falls
        var fallHipDrop = 0.25       // hips within 25% of shoulder-to-ice of the ice itself
        var fallHold = 0.5           // ...for at least half a second
        var fallStillTurning = 0.8   // turns per second above this = a sit spin, not a fall

        // Spins
        var spinTurnsPerSecond = 1.0
        var spinWindow = 1.2         // seconds looked at together
        var spinLeast = 1.2          // ignore anything shorter than this
        var spinTravel = 0.6         // feet stay within 60% of shoulder-to-ice (not skating away)
        var spinWobble = 0.06        // the shoulder line has to swing this far to count as a turn

        // Old sessions, box only
        var boxJumpRise = 0.20
        var boxJumpLanded = 0.08
        var boxFallShrink = 0.6
        var boxFallHold = 0.5
        var boxSpinWobble = 0.12
        var boxSpinCrossings = 5

        var gap = 0.5                // longer than this without me = a break in the track
        var merge = 1.5              // two finds closer than this are the same moment
    }

    static func find(in track: [TrackSample], tuning: Tuning = Tuning()) -> [Found] {
        var found: [Found] = []
        for run in continuousRuns(track, gap: tuning.gap) where run.count >= 15 {
            let frames = run.compactMap { Frame($0) }
            if frames.count >= run.count / 2 && frames.count >= 15 {
                found += jumps(frames, tuning)
                found += falls(frames, tuning)
                found += spins(frames, tuning)
            } else {
                found += boxJumps(run, tuning)
                found += boxFalls(run, tuning)
                found += boxSpins(run, tuning)
            }
        }
        return merge(found, tuning)
    }

    /// Splits the track wherever the skater was lost for a moment.
    private static func continuousRuns(_ track: [TrackSample], gap: Double) -> [[TrackSample]] {
        var runs: [[TrackSample]] = []
        var current: [TrackSample] = []
        for s in track {
            if let last = current.last, s.t - last.t > gap {
                runs.append(current)
                current = []
            }
            current.append(s)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    // MARK: What one frame boils down to

    /// A frame with joints, reduced to the four numbers the rules are written in.
    private struct Frame {
        var t: Double
        var feet: Double        // lowest ankle (y grows downward, so bigger = lower)
        var hip: Double
        var scale: Double       // shoulders to the ice
        var span: Double        // shoulder line width, signed: flips sign every half turn

        init?(_ s: TrackSample) {
            guard let p = s.p, let feet = p.feetY, let hip = p.hip,
                  let scale = p.scale, scale > 0.01 else { return nil }
            self.t = s.t
            self.feet = feet
            self.hip = hip.y
            self.scale = scale
            let shoulders = p.shoulderSpan ?? 0
            let hips = p.hipSpan
            // Hips turn with the shoulders; averaging the two is steadier when an arm hides one.
            self.span = (hips.map { (shoulders + $0) / 2 } ?? shoulders) / scale
        }
    }

    private static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// What "normal" looked like just before `i`: the median over the second and a half before it,
    /// ending a little early so the takeoff itself doesn't pollute the baseline.
    private static func baseline(_ f: [Frame], before i: Int, seconds: Double = 1.5,
                                 skip: Double = 0.15) -> (feet: Double, hip: Double, scale: Double)? {
        let now = f[i].t
        var past: [Frame] = []
        var j = i - 1
        while j >= 0, now - f[j].t <= seconds {
            if now - f[j].t >= skip { past.append(f[j]) }
            j -= 1
        }
        guard past.count >= 5 else { return nil }
        return (median(past.map(\.feet)), median(past.map(\.hip)), median(past.map(\.scale)))
    }

    /// Turns per second over a stretch of frames.
    ///
    /// The shoulder line narrows to nothing and opens out again twice per turn, so its sign
    /// changes twice per turn. The swing has to get past `wobble` between sign changes, otherwise
    /// a skater standing side-on to the camera (where the line sits near zero and jitters) would
    /// read as spinning.
    private static func turns(_ f: ArraySlice<Frame>, wobble: Double) -> Double {
        guard let first = f.first, let last = f.last, last.t > first.t else { return 0 }
        var crossings = 0
        var sign = 0
        for frame in f {
            let s = frame.span
            guard abs(s) >= wobble else { continue }      // too near zero to trust the sign
            let now = s > 0 ? 1 : -1
            if sign == 0 {
                sign = now
            } else if now != sign {
                crossings += 1
                sign = now
            }
        }
        return Double(crossings) / 2 / (last.t - first.t)
    }

    // MARK: Jumps

    private static func jumps(_ f: [Frame], _ k: Tuning) -> [Found] {
        var out: [Found] = []
        var inAir = false
        var takeoff = 0.0, base = (feet: 0.0, hip: 0.0, scale: 1.0), peak = 0.0, peakT = 0.0

        for i in f.indices {
            let s = f[i]
            if !inAir {
                guard let b = baseline(f, before: i) else { continue }
                let rise = (b.feet - s.feet) / b.scale
                let hipRise = (b.hip - s.hip) / b.scale
                if rise > k.jumpRise && hipRise > k.jumpHipRise {
                    inAir = true
                    takeoff = s.t
                    base = b
                    peak = rise
                    peakT = s.t
                }
            } else {
                let rise = (base.feet - s.feet) / base.scale
                if rise > peak { peak = rise; peakT = s.t }
                let air = s.t - takeoff
                if rise < k.jumpLanded {
                    if air >= k.jumpMinAir && air <= k.jumpMaxAir {
                        out.append(Found(time: peakT, start: takeoff - 3, end: s.t + 2, hint: "jump"))
                    }
                    inAir = false
                } else if air > k.jumpMaxAir {
                    inAir = false    // up too long to be a jump (lost joints, camera bumped...)
                }
            }
        }
        return out
    }

    // MARK: Falls

    private static func falls(_ f: [Frame], _ k: Tuning) -> [Found] {
        var out: [Found] = []
        var downSince: Double?
        var baseScale = 1.0
        var cooldownUntil = -Double.infinity

        for i in f.indices {
            let s = f[i]
            if s.t < cooldownUntil { continue }
            if downSince == nil {
                guard let b = baseline(f, before: i, seconds: 2) else { continue }
                if (s.feet - s.hip) / b.scale < k.fallHipDrop {
                    downSince = s.t
                    baseScale = b.scale
                }
            } else if let since = downSince {
                let stillDown = (s.feet - s.hip) / baseScale < k.fallHipDrop
                if !stillDown {
                    downSince = nil                       // got straight back up: not a fall
                } else if s.t - since >= k.fallHold {
                    // Low hips and still turning fast is a sit spin, not a fall.
                    let window = f.filter { $0.t >= since - 0.2 && $0.t <= s.t }
                    let spinning = turns(window[...], wobble: k.spinWobble) > k.fallStillTurning
                    if !spinning {
                        out.append(Found(time: since, start: since - 3, end: since + 3, hint: "fall"))
                        cooldownUntil = s.t + 3
                    }
                    downSince = nil
                }
            }
        }
        return out
    }

    // MARK: Spins

    private static func spins(_ f: [Frame], _ k: Tuning) -> [Found] {
        var marked: [(start: Double, end: Double)] = []
        var t = f[0].t
        let lastT = f[f.count - 1].t
        var lo = 0, hi = 0

        while t + k.spinWindow <= lastT {
            while lo < f.count && f[lo].t < t { lo += 1 }
            while hi < f.count && f[hi].t < t + k.spinWindow { hi += 1 }
            let window = f[lo..<hi]
            if window.count >= 12, isSpin(window, k) {
                if let last = marked.last, t <= last.end {
                    marked[marked.count - 1].end = t + k.spinWindow
                } else {
                    marked.append((t, t + k.spinWindow))
                }
            }
            t += 0.3
        }
        return marked
            .filter { $0.end - $0.start >= k.spinLeast }
            .map { Found(time: ($0.start + $0.end) / 2, start: $0.start - 1, end: $0.end + 1, hint: "spin") }
    }

    private static func isSpin(_ w: ArraySlice<Frame>, _ k: Tuning) -> Bool {
        guard turns(w, wobble: k.spinWobble) >= k.spinTurnsPerSecond else { return false }
        let scale = median(w.map(\.scale))
        guard scale > 0 else { return false }
        let feet = w.map(\.feet)
        guard let high = feet.min(), let low = feet.max() else { return false }
        return (low - high) / scale < k.spinTravel
    }

    // MARK: Old sessions: box shapes only

    private static func boxJumps(_ run: [TrackSample], _ k: Tuning) -> [Found] {
        var out: [Found] = []
        var lo = 0
        var inAir = false
        var takeoff = 0.0, baseFeet = 0.0, baseH = 0.0, peak = 0.0, peakT = 0.0

        for i in run.indices {
            let s = run[i]
            let feet = s.y + s.h
            if !inAir {
                while lo < i && run[lo].t < s.t - 1.5 { lo += 1 }
                let past = run[lo..<i].filter { $0.t < s.t - 0.1 }
                guard past.count >= 5 else { continue }
                let bf = median(past.map { $0.y + $0.h })
                let bh = median(past.map(\.h))
                guard bh > 0 else { continue }
                let rise = (bf - feet) / bh
                if rise > k.boxJumpRise {
                    inAir = true
                    takeoff = s.t
                    baseFeet = bf
                    baseH = bh
                    peak = rise
                    peakT = s.t
                }
            } else {
                let rise = (baseFeet - feet) / baseH
                if rise > peak { peak = rise; peakT = s.t }
                let air = s.t - takeoff
                if rise < k.boxJumpLanded {
                    if air >= k.jumpMinAir && air <= k.jumpMaxAir {
                        out.append(Found(time: peakT, start: takeoff - 3, end: s.t + 2, hint: "jump"))
                    }
                    inAir = false
                } else if air > k.jumpMaxAir {
                    inAir = false
                }
            }
        }
        return out
    }

    private static func boxFalls(_ run: [TrackSample], _ k: Tuning) -> [Found] {
        var out: [Found] = []
        var lo = 0
        var shortSince: Double?
        var baseAtStart = 0.0
        var cooldownUntil = -Double.infinity

        for i in run.indices {
            let s = run[i]
            if s.t < cooldownUntil { continue }
            while lo < i && run[lo].t < s.t - 2 { lo += 1 }
            let past = run[lo..<i].filter { $0.t < s.t - 0.2 }
            if shortSince == nil {
                guard past.count >= 5 else { continue }
                let bh = median(past.map(\.h))
                if s.h < bh * k.boxFallShrink {
                    shortSince = s.t
                    baseAtStart = bh
                }
            } else if let since = shortSince {
                if s.h >= baseAtStart * k.boxFallShrink {
                    shortSince = nil
                } else if s.t - since >= k.boxFallHold {
                    out.append(Found(time: since, start: since - 3, end: since + 3, hint: "fall"))
                    shortSince = nil
                    cooldownUntil = s.t + 3
                }
            }
        }
        return out
    }

    private static func boxSpins(_ run: [TrackSample], _ k: Tuning) -> [Found] {
        var spinning: [(start: Double, end: Double)] = []
        var lo = 0, hi = 0
        var t = run[0].t
        let lastT = run[run.count - 1].t

        while t + 2.0 <= lastT {
            while lo < run.count && run[lo].t < t { lo += 1 }
            while hi < run.count && run[hi].t < t + 2.0 { hi += 1 }
            let w = Array(run[lo..<hi])
            if w.count >= 15 && boxIsSpin(w, k) {
                if let last = spinning.last, t <= last.end {
                    spinning[spinning.count - 1].end = t + 2.0
                } else {
                    spinning.append((t, t + 2.0))
                }
            }
            t += 0.5
        }
        return spinning.map {
            Found(time: ($0.start + $0.end) / 2, start: $0.start - 1, end: $0.end + 1, hint: "spin")
        }
    }

    private static func boxIsSpin(_ w: [TrackSample], _ k: Tuning) -> Bool {
        let widths = w.map(\.w)
        let meanW = widths.reduce(0, +) / Double(widths.count)
        let meanH = w.map(\.h).reduce(0, +) / Double(w.count)
        guard meanW > 0, meanH > 0 else { return false }
        let sd = (widths.map { ($0 - meanW) * ($0 - meanW) }.reduce(0, +) / Double(widths.count)).squareRoot()
        guard sd / meanW > k.boxSpinWobble else { return false }
        var crossings = 0
        for (a, b) in zip(widths, widths.dropFirst()) where (a - meanW) * (b - meanW) < 0 {
            crossings += 1
        }
        guard crossings >= k.boxSpinCrossings else { return false }
        let feet = w.map { $0.y + $0.h }
        return ((feet.max() ?? 0) - (feet.min() ?? 0)) / meanH < 0.15
    }

    // MARK: Tidying up

    /// Two finds close together are the same moment (a jump that ends in a fall, say).
    private static func merge(_ found: [Found], _ k: Tuning) -> [Found] {
        var out: [Found] = []
        for f in found.sorted(by: { $0.time < $1.time }) {
            if let last = out.last, f.time - last.time < k.merge || f.start < last.end - 2 {
                var m = last
                if !m.hint.contains(f.hint) { m.hint += " + " + f.hint }
                m.start = min(m.start, f.start)
                m.end = max(m.end, f.end)
                out[out.count - 1] = m
            } else {
                out.append(f)
            }
        }
        return out
    }
}
