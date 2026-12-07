import Foundation

/// Finds "something happened here" moments from the tracking box saved while recording.
/// It only says jump / spin / fall as a hint. Which element it was, I label myself.
///
///   jump = the feet (bottom of the box) go up fast and come back down within about a second
///   spin = staying in one place while the box keeps getting wider and narrower
///   fall = the box suddenly gets much shorter and stays short
///
/// All numbers are relative to my height in the picture, so distance from the camera doesn't matter.
/// These thresholds are first guesses. Tune them by comparing with moments I labeled by hand.
enum AutoMarker {
    struct Found {
        var time: Double
        var start: Double
        var end: Double
        var hint: String
    }

    // Tuning
    static let jumpRise = 0.20        // feet go up by 20% of my height
    static let jumpLanded = 0.08      // back within 8% = landed
    static let jumpMinAir = 0.15      // seconds
    static let jumpMaxAir = 1.2
    static let fallShrink = 0.6       // box height drops below 60% of normal
    static let fallHold = 0.5         // ...for at least half a second
    static let spinWindow = 2.0       // seconds looked at together
    static let spinWidthWobble = 0.12 // width changes by 12% or more
    static let spinCrossings = 5      // width goes above/below its average 5+ times in the window
    static let spinFeetSteady = 0.15  // feet stay within 15% of my height (not skating away)

    static func find(in track: [TrackSample]) -> [Found] {
        var found: [Found] = []
        for run in continuousRuns(track) where run.count >= 15 {
            found += jumps(run)
            found += falls(run)
            found += spins(run)
        }
        return merge(found)
    }

    // MARK: Pieces

    /// Splits the track wherever we lost the skater for more than half a second.
    private static func continuousRuns(_ track: [TrackSample]) -> [[TrackSample]] {
        var runs: [[TrackSample]] = []
        var current: [TrackSample] = []
        for s in track {
            if let last = current.last, s.t - last.t > 0.5 {
                runs.append(current)
                current = []
            }
            current.append(s)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    private static func jumps(_ run: [TrackSample]) -> [Found] {
        var out: [Found] = []
        var lo = 0
        var inAir = false
        var takeoff = 0.0, baseFeet = 0.0, baseH = 0.0, peak = 0.0, peakT = 0.0

        for i in run.indices {
            let s = run[i]
            let feet = s.y + s.h          // y grows downward, so smaller = higher
            if !inAir {
                while lo < i && run[lo].t < s.t - 1.5 { lo += 1 }
                let past = run[lo..<i].filter { $0.t < s.t - 0.1 }
                guard past.count >= 5 else { continue }
                let bf = median(past.map { $0.y + $0.h })
                let bh = median(past.map(\.h))
                guard bh > 0 else { continue }
                let rise = (bf - feet) / bh
                if rise > jumpRise {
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
                if rise < jumpLanded {
                    if air >= jumpMinAir && air <= jumpMaxAir {
                        out.append(Found(time: peakT, start: takeoff - 3, end: s.t + 2, hint: "jump"))
                    }
                    inAir = false
                } else if air > jumpMaxAir {
                    inAir = false   // up too long, not a jump (stepped off, camera bumped...)
                }
            }
        }
        return out
    }

    private static func falls(_ run: [TrackSample]) -> [Found] {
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
                if s.h < bh * fallShrink {
                    shortSince = s.t
                    baseAtStart = bh
                }
            } else if let since = shortSince {
                if s.h >= baseAtStart * fallShrink {
                    shortSince = nil                      // popped back up, wasn't a fall
                } else if s.t - since >= fallHold {
                    out.append(Found(time: since, start: since - 3, end: since + 3, hint: "fall"))
                    shortSince = nil
                    cooldownUntil = s.t + 3
                }
            }
        }
        return out
    }

    private static func spins(_ run: [TrackSample]) -> [Found] {
        var spinning: [(start: Double, end: Double)] = []
        var lo = 0
        var hi = 0
        var t = run[0].t
        let lastT = run[run.count - 1].t

        while t + spinWindow <= lastT {
            while lo < run.count && run[lo].t < t { lo += 1 }
            while hi < run.count && run[hi].t < t + spinWindow { hi += 1 }
            let w = run[lo..<hi]
            if w.count >= 15 && isSpin(Array(w)) {
                if let last = spinning.last, t <= last.end {
                    spinning[spinning.count - 1].end = t + spinWindow
                } else {
                    spinning.append((t, t + spinWindow))
                }
            }
            t += 0.5
        }
        return spinning.map { s in
            Found(time: (s.start + s.end) / 2, start: s.start - 1, end: s.end + 1, hint: "spin")
        }
    }

    private static func isSpin(_ w: [TrackSample]) -> Bool {
        let widths = w.map(\.w)
        let meanW = widths.reduce(0, +) / Double(widths.count)
        let meanH = w.map(\.h).reduce(0, +) / Double(w.count)
        guard meanW > 0, meanH > 0 else { return false }
        let sd = (widths.map { ($0 - meanW) * ($0 - meanW) }.reduce(0, +) / Double(widths.count)).squareRoot()
        guard sd / meanW > spinWidthWobble else { return false }
        var crossings = 0
        for (a, b) in zip(widths, widths.dropFirst()) where (a - meanW) * (b - meanW) < 0 {
            crossings += 1
        }
        guard crossings >= spinCrossings else { return false }
        let feet = w.map { $0.y + $0.h }
        return ((feet.max() ?? 0) - (feet.min() ?? 0)) / meanH < spinFeetSteady
    }

    /// Two finds closer than 1.5 s are the same moment (a jump that ends in a fall, etc.).
    private static func merge(_ found: [Found]) -> [Found] {
        var out: [Found] = []
        for f in found.sorted(by: { $0.time < $1.time }) {
            if let last = out.last, f.time - last.time < 1.5 || f.start < last.end - 2 {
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

    private static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
