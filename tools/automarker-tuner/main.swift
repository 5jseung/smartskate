import Foundation

// Scores auto-marking against the moments I marked by hand with the remote, using the tracking
// logs copied off the phone. Point it at the app's folder and it says how many of my marks
// auto-marking found, how much it invented, and whether its jump / spin / fall guesses line up
// with the labels I gave those moments in the review.
//
// The whole point is that thresholds can be fixed here, in seconds, instead of by going back to
// the rink and guessing. Run it through tools/tune.sh.

// MARK: Reading what came off the phone

struct Data_ {
    var sessions: [Session]
    var tracks: [UUID: [TrackSample]]
}

func load(_ path: String) -> Data_ {
    var folder = URL(fileURLWithPath: path)
    var sessionsURL = folder
    if folder.lastPathComponent == "sessions.json" {
        folder = folder.deletingLastPathComponent()
    } else {
        sessionsURL = folder.appendingPathComponent("sessions.json")
    }
    guard let raw = try? Foundation.Data(contentsOf: sessionsURL) else {
        print("No sessions.json at \(sessionsURL.path)")
        print("Copy the app's folder off the phone first: Files > On My iPhone > SmartSkate.")
        exit(1)
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let sessions = try? decoder.decode([Session].self, from: raw) else {
        print("Couldn't read \(sessionsURL.path)")
        exit(1)
    }

    var tracks: [UUID: [TrackSample]] = [:]
    for s in sessions {
        if let inline = s.track, !inline.isEmpty {
            tracks[s.id] = inline
        } else if let name = s.trackFile,
                  let d = try? Foundation.Data(contentsOf: folder.appendingPathComponent("Tracks").appendingPathComponent(name)),
                  let samples = try? JSONDecoder().decode([TrackSample].self, from: d) {
            tracks[s.id] = samples
        }
    }
    return Data_(sessions: sessions, tracks: tracks)
}

// MARK: Scoring

/// I press Mark *after* the element, so a mark at 61.4 s is about an element that happened
/// somewhere in the few seconds before it. An auto moment counts as the same thing if it lands
/// in that window.
let beforeMark = 4.0
let afterMark = 1.0

struct Score {
    var marks = 0            // moments I marked by hand
    var matched = 0          // ...that auto-marking also found
    var autoTotal = 0
    var autoSpare = 0        // auto moments that match nothing I marked
    var hintRight = 0        // matched, labeled, and the jump/spin/fall guess agreed
    var hintWrong = 0
    var missed: [(session: Date, time: Double, label: String)] = []
    var spare: [(session: Date, time: Double, hint: String)] = []

    var recall: Double { marks == 0 ? 0 : Double(matched) / Double(marks) }
    var precision: Double { autoTotal == 0 ? 0 : Double(autoTotal - autoSpare) / Double(autoTotal) }
}

/// "Scratch spin" -> spin, "Salchow" -> jump, anything I marked as a fall -> fall.
func expectedHint(_ moment: Moment) -> String? {
    if moment.result == .fell { return "fall" }
    guard let label = moment.label?.lowercased() else { return nil }
    if label.contains("spin") { return "spin" }
    return "jump"
}

func score(_ data: Data_, _ tuning: AutoMarker.Tuning, keepLists: Bool) -> Score {
    var out = Score()
    for session in data.sessions {
        guard let track = data.tracks[session.id], track.count > 15 else { continue }
        let mine = session.moments.filter { $0.source != .auto }
        let auto = AutoMarker.find(in: track, tuning: tuning)

        out.marks += mine.count
        out.autoTotal += auto.count

        for mark in mine {
            let hit = auto.first { $0.time >= mark.time - beforeMark && $0.time <= mark.time + afterMark }
            if let hit {
                out.matched += 1
                if let want = expectedHint(mark) {
                    if hit.hint.contains(want) { out.hintRight += 1 } else { out.hintWrong += 1 }
                }
            } else if keepLists {
                out.missed.append((session.date, mark.time, mark.label ?? "unlabeled"))
            }
        }
        for found in auto {
            let near = mine.contains { found.time >= $0.time - beforeMark && found.time <= $0.time + afterMark }
            if !near {
                out.autoSpare += 1
                if keepLists { out.spare.append((session.date, found.time, found.hint)) }
            }
        }
    }
    return out
}

func clock(_ seconds: Double) -> String {
    let t = max(0, Int(seconds))
    return String(format: "%d:%02d", t / 60, t % 60)
}

func day(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "d MMM HH:mm"
    return f.string(from: d)
}

// MARK: Run

let args = Array(CommandLine.arguments.dropFirst())
guard let path = args.first(where: { !$0.hasPrefix("--") }) else {
    print("usage: tools/tune.sh <folder copied off the phone> [--sweep] [--list]")
    exit(1)
}
let data = load(path)
let withJoints = data.tracks.values.filter { t in t.contains { $0.p != nil } }.count

print("")
print("\(data.sessions.count) sessions, \(data.tracks.count) with a tracking log, \(withJoints) with joints")
for s in data.sessions {
    guard let t = data.tracks[s.id] else { continue }
    let mine = s.moments.filter { $0.source != .auto }.count
    let joints = t.filter { $0.p != nil }.count
    let hz = t.count > 1 ? Double(t.count) / max(0.001, t[t.count - 1].t - t[0].t) : 0
    print(String(format: "  %@  %@ long, %d samples (%.0f/s, %d%% with joints), %d of my marks",
                 day(s.date), clock(s.duration), t.count, hz,
                 t.isEmpty ? 0 : joints * 100 / t.count, mine))
}

let base = AutoMarker.Tuning()
let now = score(data, base, keepLists: true)

print("")
print("With the thresholds as they are:")
print(String(format: "  found %d of my %d marks (recall %.0f%%)", now.matched, now.marks, now.recall * 100))
print(String(format: "  made %d moments, %d of them about nothing I marked (precision %.0f%%)",
             now.autoTotal, now.autoSpare, now.precision * 100))
if now.hintRight + now.hintWrong > 0 {
    print(String(format: "  jump/spin/fall guess agreed with my label %d of %d times",
                 now.hintRight, now.hintRight + now.hintWrong))
}

if args.contains("--list") {
    if !now.missed.isEmpty {
        print("")
        print("Marks it missed (watch these and see what the element looked like):")
        for m in now.missed.prefix(40) { print("  \(day(m.session))  \(clock(m.time))  \(m.label)") }
    }
    if !now.spare.isEmpty {
        print("")
        print("Moments it invented (watch these and see what set it off):")
        for m in now.spare.prefix(40) { print("  \(day(m.session))  \(clock(m.time))  \(m.hint)") }
    }
}

if args.contains("--sweep") {
    // One threshold at a time, the rest left at their defaults. Looking for the point where
    // recall stops improving and precision starts falling off a cliff.
    func sweep(_ name: String, _ values: [Double], _ apply: (inout AutoMarker.Tuning, Double) -> Void) {
        print("")
        print("\(name):")
        for v in values {
            var t = base
            apply(&t, v)
            let s = score(data, t, keepLists: false)
            print(String(format: "  %6.2f   recall %3.0f%%   precision %3.0f%%   (%d found, %d invented)",
                         v, s.recall * 100, s.precision * 100, s.autoTotal, s.autoSpare))
        }
    }
    sweep("jumpRise", [0.10, 0.13, 0.15, 0.17, 0.20, 0.24, 0.30]) { $0.jumpRise = $1 }
    sweep("jumpHipRise", [0.02, 0.04, 0.07, 0.10, 0.14]) { $0.jumpHipRise = $1 }
    sweep("jumpMinAir", [0.10, 0.15, 0.18, 0.25, 0.35]) { $0.jumpMinAir = $1 }
    sweep("fallHipDrop", [0.15, 0.20, 0.25, 0.30, 0.40]) { $0.fallHipDrop = $1 }
    sweep("fallHold", [0.3, 0.4, 0.5, 0.7, 1.0]) { $0.fallHold = $1 }
    sweep("spinTurnsPerSecond", [0.6, 0.8, 1.0, 1.3, 1.7, 2.2]) { $0.spinTurnsPerSecond = $1 }
    sweep("spinWobble", [0.03, 0.045, 0.06, 0.09, 0.13]) { $0.spinWobble = $1 }
    sweep("spinTravel", [0.3, 0.45, 0.6, 0.8, 1.1]) { $0.spinTravel = $1 }
}
print("")
