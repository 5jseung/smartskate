import AVFoundation
import CoreImage
import Foundation
import Vision

// Runs the app's real PersonTracker against the Mac's camera, so the whole chain can be tried at
// a desk instead of at the rink: pose detection, the cropping, enrolling by jacket colour, losing
// and finding the person again, and what it would tell the stand to do.
//
// The Mac's camera hands over upright frames, but the phone's camera hands over sideways ones, so
// the frames are turned sideways first. That way the tracker runs exactly the code path it runs on
// the phone, orientation handling included.
//
//   tools/bench.sh [--drill] [--seconds 25] [--voice] [--front] [--save <file.json>]
//
// --drill walks through a 36 second routine out loud — stand still, walk across, crouch, jump,
// turn on the spot, leave the picture, come back — and says what the tracker did with each one.
// Stand in front of the camera and do what it says. Without --drill it just watches for a while.

// MARK: Options

var seconds = 25.0
var drill = false
var speakOutLoud = false
var mirrored = false
var savePath: String?
var args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    switch args[i] {
    case "--seconds": i += 1; seconds = Double(args[i]) ?? 25
    case "--drill": drill = true; if seconds < 44 { seconds = 44 }
    case "--voice": speakOutLoud = true
    case "--front": mirrored = true
    case "--save": i += 1; savePath = args[i]
    default: break
    }
    i += 1
}

// MARK: Turning upright frames back into phone-shaped ones

final class Sideways {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero

    /// The reverse of what the phone's camera does: the tracker will apply `.right` (or
    /// `.leftMirrored`) and get an upright picture back.
    func make(from source: CVPixelBuffer, mirrored: Bool) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: source).oriented(mirrored ? .rightMirrored : .left)
        let extent = image.extent
        let shifted = image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
        if pool == nil || size != extent.size {
            size = extent.size
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(extent.width),
                kCVPixelBufferHeightKey as String: Int(extent.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
            ]
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p)
            pool = p
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess,
              let out else { return nil }
        context.render(shifted, to: out)
        return out
    }
}

func wrap(_ pixels: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
    var format: CMFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels,
                                                       formatDescriptionOut: &format) == noErr,
          let format else { return nil }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                    presentationTimeStamp: time, decodeTimeStamp: .invalid)
    var out: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels,
                                                   formatDescription: format, sampleTiming: &timing,
                                                   sampleBufferOut: &out) == noErr else { return nil }
    return out
}

// MARK: What we learn from the run

final class Report {
    var frames = 0
    var updates = 0
    var tracked = 0
    var withPose = 0
    var intents: [String: Int] = [:]
    var speeds: [Int] = []
    var messages: [String] = []
    var samples: [TrackSample] = []
    var started = Date()
}
let report = Report()
let tracker = PersonTracker()
let sideways = Sideways()
var controller = PanController()
let trackLog = TrackLog()

tracker.voice.enabled = speakOutLoud
tracker.setMirrored(mirrored)

tracker.onUpdate = { update in
    report.updates += 1
    switch update.intent {
    case .hold:
        report.intents["hold", default: 0] += 1
        controller.relax()
    case let .follow(x, vx):
        report.intents["follow", default: 0] += 1
        report.speeds.append(controller.speed(x: x, vx: vx))
    case .sweep(let d):
        report.intents["sweep \(d > 0 ? "right" : "left")", default: 0] += 1
        controller.relax()
    }
    if let box = update.box {
        report.tracked += 1
        if update.pose?.usable == true { report.withPose += 1 }
        trackLog.add(box, pose: update.pose, at: Date().timeIntervalSince(report.started))
    }
}

// MARK: Camera

let session = AVCaptureSession()
let output = AVCaptureVideoDataOutput()
let frames = DispatchQueue(label: "bench.frames")

func start() {
    guard let device = AVCaptureDevice.default(for: .video) else {
        print("No camera on this Mac.")
        exit(1)
    }
    guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
        print("Couldn't open \(device.localizedName).")
        exit(1)
    }
    session.beginConfiguration()
    session.addInput(input)
    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(Feeder.shared, queue: frames)
    if session.canAddOutput(output) { session.addOutput(output) }
    session.commitConfiguration()
    session.startRunning()
    print("Camera: \(device.localizedName)")
}

final class Feeder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = Feeder()
    func captureOutput(_ out: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sample),
              let turned = sideways.make(from: pixels, mirrored: mirrored),
              let phoneShaped = wrap(turned, at: CMSampleBufferGetPresentationTimeStamp(sample)) else { return }
        report.frames += 1
        tracker.process(phoneShaped)
    }
}

// MARK: Run

switch AVCaptureDevice.authorizationStatus(for: .video) {
case .authorized:
    start()
case .notDetermined:
    print("Asking for camera access — say yes in the dialog…")
    let wait = DispatchSemaphore(value: 0)
    var ok = false
    AVCaptureDevice.requestAccess(for: .video) { ok = $0; wait.signal() }
    _ = wait.wait(timeout: .now() + 60)
    if ok { start() } else {
        print("No camera access. Allow it for your terminal in System Settings > Privacy & Security > Camera.")
        exit(1)
    }
default:
    print("Camera access is off for this terminal.")
    print("Turn it on in System Settings > Privacy & Security > Camera, then run this again.")
    exit(1)
}

// The instructions are spoken, because while this runs you're standing in front of the camera,
// not reading the terminal. Same reason the app talks to me on the ice.
let announcer = AVSpeechSynthesizer()
func announce(_ text: String) {
    let u = AVSpeechUtterance(string: text)
    u.rate = 0.52
    announcer.speak(u)
}

report.started = Date()
print("Running for \(Int(seconds))s. Stand where the camera can see you.\n")

func note(_ s: String) {
    let t = Date().timeIntervalSince(report.started)
    let line = String(format: "%5.1fs  %@", t, s)
    print(line)
    report.messages.append(line)
}

var lastMessage = ""
let watcher = Timer(timeInterval: 0.25, repeats: true) { _ in
    if tracker.message != lastMessage {
        lastMessage = tracker.message
        note("“\(tracker.message)”   [\(tracker.state)]")
    }
}
RunLoop.main.add(watcher, forMode: .default)

// A line a second, so there's something to read back afterwards about every phase.
var lastFrames = 0, lastUpdates = 0
RunLoop.main.add(Timer(timeInterval: 1, repeats: true) { _ in
    let fps = report.frames - lastFrames, ups = report.updates - lastUpdates
    lastFrames = report.frames; lastUpdates = report.updates
    let where_ = tracker.box.map { String(format: "x=%.2f h=%.2f", $0.midX, $0.height) } ?? "—"
    let motor = report.speeds.last ?? 0
    note(String(format: "%-8@ %@  motor %+4d   camera %2d/s  tracker %2d/s",
                String(describing: tracker.state), where_, motor, fps, ups))
}, forMode: .default)

// What the record screen would do, and what I should be doing while it does it.
var steps: [(Double, String, String, () -> Void)]
if drill {
    steps = [
        (0.3,  "", "Stand in front of the camera. Starting in five seconds", {}),
        (8.0,  "", "Stand in the middle, facing the camera", {}),
        (11.0, "tap yourself (enrolling my colours)", "Tapping you now. Hold still",
               { tracker.pick(at: CGPoint(x: 0.5, y: 0.5)) }),
        (12.5, "remote 0, because the tap found no one", "",
               { if tracker.state != .tracking { tracker.pickMe() } }),
        (14.0, "", "Now walk slowly to your left", {}),
        (18.0, "", "And back to your right", {}),
        (22.0, "", "Stop, and crouch right down", {}),
        (25.0, "", "Stand back up", {}),
        (27.0, "", "Jump up twice", {}),
        (31.0, "", "Turn around on the spot, a few times", {}),
        (35.0, "", "Now walk out of the picture altogether", {}),
        (39.0, "", "Come back in", {}),
        (42.0, "", "Stand still. Nearly done", {})
    ]
} else {
    steps = [
        (2.0, "tap yourself in the middle of the picture (enrolling)", "",
              { tracker.pick(at: CGPoint(x: 0.5, y: 0.5)) }),
        (seconds * 0.45, "remote 200+ (stop following)", "", { tracker.stopFollowing() }),
        (seconds * 0.55, "remote 0 (find me by my colours)", "", { tracker.pickMe() })
    ]
}
for (at, what, spoken, action) in steps {
    RunLoop.main.add(Timer(timeInterval: at, repeats: false) { _ in
        if !what.isEmpty { note("→ \(what)") }
        if !spoken.isEmpty {
            note("say: \(spoken)")
            announce(spoken)
        }
        action()
    }, forMode: .default)
}

RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in
    session.stopRunning()
    let elapsed = Date().timeIntervalSince(report.started)
    print("")
    print("— after \(Int(elapsed))s —")
    print(String(format: "camera frames      %d (%.0f/s)", report.frames, Double(report.frames) / elapsed))
    print(String(format: "tracker updates    %d (%.0f/s)", report.updates, Double(report.updates) / elapsed))
    if report.updates > 0 {
        print(String(format: "had a person       %d of %d updates (%.0f%%)",
                     report.tracked, report.updates, Double(report.tracked) / Double(report.updates) * 100))
    }
    if report.tracked > 0 {
        print(String(format: "joints good enough %d of %d (%.0f%%)",
                     report.withPose, report.tracked, Double(report.withPose) / Double(report.tracked) * 100))
    }
    print("what it told the stand: " + report.intents.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", "))
    if !report.speeds.isEmpty {
        let moving = report.speeds.filter { $0 != 0 }
        print(String(format: "motor speed        %d of %d frames moving, worst %d",
                     moving.count, report.speeds.count, moving.map { abs($0) }.max() ?? 0))
    }

    let samples = trackLog.samples
    print("")
    if drill {
        // Did each thing I was asked to do actually show up in the log?
        func slice(_ a: Double, _ b: Double) -> [TrackSample] { samples.filter { $0.t >= a && $0.t < b } }
        func phase(_ name: String, _ a: Double, _ b: Double, _ expect: String) {
            let part = slice(a, b)
            let seen = part.count
            let poses = part.filter { $0.p?.usable == true }.count
            let xs = part.map(\.centreX)
            let swing = (xs.max() ?? 0) - (xs.min() ?? 0)
            print(String(format: "%-26@ %3d samples, %3d with joints, moved %.2f across the picture   (wanted: %@)",
                         name, seen, poses, swing, expect))
        }
        phase("standing still", 11, 14, "tracked, barely moving")
        phase("walking left", 14, 18, "tracked, moving")
        phase("walking right", 18, 22, "tracked, moving")
        phase("crouch", 22, 27, "tracked, NOT called a fall")
        phase("jumps", 27, 31, "a jump or two")
        phase("turning on the spot", 31, 35, "a spin")
        phase("out of the picture", 35, 39, "lost, then sweeping")
        phase("back in", 39, seconds, "found again by colour")
        print("")
    }
    if samples.count > 15 {
        let found = AutoMarker.find(in: samples)
        print("auto-marking on \(samples.count) samples: \(found.isEmpty ? "nothing" : found.map { String(format: "%@ at %.1fs", $0.hint, $0.time) }.joined(separator: ", "))")
    } else {
        print("auto-marking: not enough samples (\(samples.count))")
    }
    if let savePath {
        if let data = try? JSONEncoder().encode(samples) {
            try? data.write(to: URL(fileURLWithPath: savePath))
            print("track saved to \(savePath)")
        }
    }
    exit(0)
}, forMode: .default)

RunLoop.main.run()
