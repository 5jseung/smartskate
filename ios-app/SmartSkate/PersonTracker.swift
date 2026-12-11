import AVFoundation
import CoreGraphics
import QuartzCore
import Vision

/// Follows one skater: me.
///
/// How it works, and why it's built this way:
///
/// * Detection every frame, not a tracker. The old version seeded VNTrackObjectRequest once and
///   followed image texture from there, which drifts off a spinning, blurred, shrinking skater
///   within seconds and then happily "tracks" the boards. Here, each frame asks Vision where the
///   people are and matches one of them to where I was predicted to be, so nothing accumulates.
///
/// * Pose, not boxes. VNDetectHumanBodyPoseRequest gives joints. Hips make a far steadier thing
///   to aim the stand at than a box edge, and ankles/shoulders are what AutoMarker needs to tell
///   a jump from a leg lift (see TrackSample).
///
/// * Cropped. Running pose detection on a 4K frame 30 times a second is hopeless, and shrinking
///   the whole frame leaves a skater at the far end of the rink too small to detect. So each frame
///   is cropped around where I'm predicted to be and only that piece is scaled down (FramePrep).
///
/// * Colours, to know it's me. The jacket histogram (Appearance) is checked about once a second,
///   so when the tracker wanders onto another skater it notices by itself instead of following
///   them until I happen to look at the screen.
///
/// Boxes and joints are normalized 0...1 with the origin at the TOP-left, same as SwiftUI:
/// y grows downward. FramePrep turns the frame upright first, so Vision, the overlay, the pan
/// controller and the saved track all speak the same coordinates.
final class PersonTracker: ObservableObject {
    enum State: Equatable { case idle, tracking, lost }

    /// What the stand should do about it.
    enum PanIntent: Equatable {
        case hold                              // don't move
        case follow(x: Double, vx: Double)     // skater is here, moving this fast across the picture
        case sweep(Int)                        // -1 / +1: turn slowly, looking for me
    }

    struct TrackUpdate {
        var box: CGRect?
        var pose: Pose?
        var intent: PanIntent
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var box: CGRect?
    @Published private(set) var aim: CGPoint?
    @Published private(set) var message = "Tap yourself to start following"
    @Published private(set) var enrolled = false
    /// Width / height of the camera picture, so the overlay lines up with the preview.
    @Published private(set) var aspect: CGFloat = 9.0 / 16.0

    /// Called on the main thread after every processed frame.
    var onUpdate: ((TrackUpdate) -> Void)?

    /// Spoken cues, because on the ice the screen might as well not exist.
    let voice = TrackerVoice()

    /// Turn the stand slowly to look around when I'm nowhere in the picture.
    var searchBySweeping = true

    // MARK: Tuning

    private let rate: Double = 30            // detections per second (frames in between are skipped)
    private let trackSize = CGSize(width: 288, height: 384)   // pose runs on a crop this big
    private let scanSize = CGSize(width: 540, height: 960)    // whole-picture scan for finding me
    private let patchSize = CGSize(width: 24, height: 32)     // torso patch for the colour check
    private let coastFor: Double = 0.45      // keep panning on the last known speed this long
    private let scanEvery: Double = 0.3      // seconds between whole-picture scans while lost
    private let sweepAfter: Double = 2.5     // seconds lost before the stand starts looking around
    private let sweepFlip: Double = 2.5      // seconds before the sweep turns back the other way
    private let giveUpAfter: Double = 20     // stop sweeping after this, keep watching quietly
    private let checkColoursEvery: Double = 1.0
    private let acquireMatch = 0.5           // colour match needed to say "that's me"
    private let keepMatch = 0.42             // below this for 3 checks running = wrong person
    private let poseConfidence: Float = 0.25

    // MARK: Plumbing

    private let queue = DispatchQueue(label: "tracker", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private var lastRun: Double = 0
    private var mirrored = false
    private var pendingTap: CGPoint?
    private var pendingPickMe = false
    private var resetRequested = false
    private var epoch = 0                    // bumped on reset; older results are thrown away

    /// Camera frames arrive sideways; the phone is upright, so the picture is turned right.
    /// The front camera's preview is mirrored like a mirror, so its frames are mirrored too.
    private var orientation: CGImagePropertyOrientation {
        lock.lock(); defer { lock.unlock() }
        return mirrored ? .leftMirrored : .right
    }

    // MARK: Only touched on `queue`

    private struct Target {
        var box: CGRect
        var aim: CGPoint
        var pose: Pose?
        var vx: Double = 0
        var vy: Double = 0
        var seenAt: Double
        var misses = 0
    }

    private let prep = FramePrep()
    private let poseRequest = VNDetectHumanBodyPoseRequest()
    private let peopleRequest = VNDetectHumanRectanglesRequest()
    private var target: Target?
    private var book = AppearanceBook()
    private var following = false            // am I meant to be following anyone at all
    private var lostSince: Double?
    private var lastScan: Double = 0
    private var lastColourCheck: Double = 0
    private var colourMisses = 0
    private var sweepDirection = 1
    private var sweepFlipped: Double = 0
    private var gaveUp = false
    private var aspectSent = false
    private var currentEpoch = 0

    init() {
        peopleRequest.upperBodyOnly = false
    }

    // MARK: Called from the UI

    /// true = front (selfie) camera. Starts over.
    func setMirrored(_ m: Bool) {
        lock.lock(); mirrored = m; lock.unlock()
        queue.async { self.aspectSent = false }
        reset()
    }

    /// Tap on the preview: "this is me". Normalized, top-left origin.
    /// Done at the stand, where I can see the screen, before skating out. It both starts the
    /// following and remembers what I look like, which is what makes everything after it work
    /// without touching the phone again.
    func pick(at p: CGPoint) {
        lock.lock(); pendingTap = p; lock.unlock()
    }

    /// Remote "0" from the ice: find me by my colours anywhere in the picture.
    /// Falls back to whoever is nearest the middle if nothing has been enrolled yet.
    func pickMe() {
        lock.lock(); pendingTap = nil; pendingPickMe = true; lock.unlock()
    }

    /// Remote "200+": stop following, but keep remembering what I look like.
    func stopFollowing() {
        lock.lock(); pendingTap = nil; pendingPickMe = false; resetRequested = true; epoch += 1; lock.unlock()
        voice.reset()
        box = nil
        aim = nil
        state = .idle
        message = enrolled ? "Not following. Press 0 on the remote." : "Tap yourself to start following"
    }

    func reset() { stopFollowing() }

    /// Throw away what I look like (different jacket, or it keeps grabbing the wrong person).
    func forget() {
        queue.async { self.book.clear() }
        DispatchQueue.main.async { self.enrolled = false }
        stopFollowing()
    }

    // MARK: Called for every camera frame (camera queue)

    func process(_ sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        lock.lock()
        let hasWork = pendingTap != nil || pendingPickMe || resetRequested
        if busy || (now - lastRun < 1.0 / rate && !hasWork) { lock.unlock(); return }
        busy = true
        lastRun = now
        let tap = pendingTap
        pendingTap = nil
        let pickMe = pendingPickMe
        pendingPickMe = false
        let doReset = resetRequested
        resetRequested = false
        let myEpoch = epoch
        lock.unlock()

        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            lock.lock(); busy = false; lock.unlock()
            return
        }
        queue.async {
            self.step(pixels, tap: tap, pickMe: pickMe, reset: doReset, now: now, epoch: myEpoch)
            self.lock.lock(); self.busy = false; self.lock.unlock()
        }
    }

    // MARK: One frame (tracker queue)

    private func step(_ pixels: CVPixelBuffer, tap: CGPoint?, pickMe: Bool, reset: Bool,
                      now: Double, epoch: Int) {
        currentEpoch = epoch
        let o = orientation
        prep.prime(pixels, orientation: o)
        sendAspect()

        if reset {
            target = nil
            following = false
            lostSince = nil
            gaveUp = false
            colourMisses = 0
            publish(.idle, nil, nil, .hold, nil)
        }

        if let tap {
            enrol(at: tap, in: pixels, orientation: o, now: now)
            return
        }
        if pickMe {
            following = true
            target = nil
            lostSince = now
            gaveUp = false
            colourMisses = 0
            lastScan = 0
            if book.isEmpty {
                say("Looking for whoever is in the middle", speak: "looking for you")
            } else {
                say("Looking for you…", speak: "looking for you")
            }
        }

        guard following else { return }

        if target != nil {
            follow(pixels, orientation: o, now: now)
        } else {
            lookForMe(pixels, orientation: o, now: now)
        }
    }

    // MARK: Following

    private func follow(_ pixels: CVPixelBuffer, orientation o: CGImagePropertyOrientation, now: Double) {
        guard var t = target else { return }
        let dt = max(0.001, min(0.3, now - t.seenAt))

        // Where should they be by now, and how much of the picture do we need to look at to be sure?
        let predicted = predict(t, dt: dt)
        let margin = 1.9 + Double(t.misses) * 0.6        // widen the net after a missed frame
        let crop = cropRect(around: predicted, grow: margin)
        let used = prep.settled(crop: crop)

        var candidates: [Candidate] = []
        if let small = prep.render(pixels, crop: crop, orientation: o, size: trackSize) {
            candidates = poses(in: small, mappedInto: used)
        }

        let picked = choose(candidates, near: predicted, in: pixels, orientation: o)

        guard let found = picked else {
            t.misses += 1
            target = t
            // A frame or two with nothing is normal (blur while the stand turns): keep the stand
            // moving on the last known speed rather than stalling, but not for long.
            if now - t.seenAt < coastFor {
                let coast = predict(t, dt: dt)
                publish(.tracking, coast, t.pose, .follow(x: coast.midX, vx: t.vx * 0.6), nil)
            } else {
                lose(now: now, why: "Lost you, looking…", speak: "lost you")
            }
            return
        }

        let newAim = found.aim
        t.vx = t.vx * 0.5 + ((newAim.x - t.aim.x) / dt) * 0.5
        t.vy = t.vy * 0.5 + ((newAim.y - t.aim.y) / dt) * 0.5
        t.box = found.box
        t.aim = newAim
        t.pose = found.pose
        t.seenAt = now
        t.misses = 0
        target = t

        checkItIsStillMe(found, in: pixels, orientation: o, now: now)
        guard target != nil else { return }      // the colour check dropped them

        lostSince = nil
        gaveUp = false
        publish(.tracking, t.box, t.pose, .follow(x: t.aim.x, vx: t.vx), nil)
    }

    private func predict(_ t: Target, dt: Double) -> CGRect {
        let vx = max(-1.5, min(1.5, t.vx)), vy = max(-1.5, min(1.5, t.vy))
        return t.box.offsetBy(dx: CGFloat(vx * dt), dy: CGFloat(vy * dt))
    }

    /// Of the people in the crop, which one is me? Nearest to the prediction, at about the right
    /// size. If two are close enough to argue about (someone crossing in front) the colours decide.
    private func choose(_ candidates: [Candidate], near predicted: CGRect,
                        in pixels: CVPixelBuffer, orientation o: CGImagePropertyOrientation) -> Candidate? {
        guard !candidates.isEmpty else { return nil }
        let scale = max(0.02, predicted.height)
        let centre = CGPoint(x: predicted.midX, y: predicted.midY)

        var scored: [(Candidate, Double)] = []
        for c in candidates {
            let d = Double(hypot(c.box.midX - centre.x, c.box.midY - centre.y)) / Double(scale)
            let ratio = Double(c.box.height / max(0.005, predicted.height))
            guard d < 1.6, ratio > 0.5, ratio < 2.0 else { continue }
            scored.append((c, d + 1.5 * abs(log(ratio)) - 0.4 * Double(c.confidence)))
        }
        guard let best = scored.min(by: { $0.1 < $1.1 }) else { return nil }

        let contenders = scored.filter { $0.1 < best.1 + 0.35 }
        guard contenders.count > 1, !book.isEmpty else { return best.0 }

        let byColour = contenders.compactMap { pair -> (Candidate, Double)? in
            guard let s = signature(of: pair.0, in: pixels, orientation: o) else { return nil }
            return (pair.0, book.match(s))
        }
        return byColour.max(by: { $0.1 < $1.1 })?.0 ?? best.0
    }

    /// About once a second, is the skater being followed still wearing my jacket?
    /// Three bad checks in a row and we let go — better to look for me again than to spend the
    /// rest of the session filming somebody else.
    private func checkItIsStillMe(_ found: Candidate, in pixels: CVPixelBuffer,
                                  orientation o: CGImagePropertyOrientation, now: Double) {
        guard !book.isEmpty, now - lastColourCheck > checkColoursEvery else { return }
        lastColourCheck = now
        guard let s = signature(of: found, in: pixels, orientation: o) else { return }
        let m = book.match(s)
        if m >= 0.7 {
            colourMisses = 0
            book.learn(s)
        } else if m >= keepMatch {
            colourMisses = 0
        } else {
            colourMisses += 1
            if colourMisses >= 3 {
                colourMisses = 0
                target = nil
                lostSince = now
                lastScan = 0
                publish(.lost, nil, nil, .hold, "That's not me — looking again…")
                voice.say("wrong person, looking again")
            }
        }
    }

    private func lose(now: Double, why: String, speak: String) {
        target = nil
        lostSince = now
        lastScan = 0
        colourMisses = 0
        publish(.lost, nil, nil, .hold, why)
        voice.say(speak)
    }

    // MARK: Finding me again

    /// Scans the whole picture every so often. Anyone found gets their colours compared with mine;
    /// the best match above the threshold wins. With nothing enrolled this falls back to the old
    /// behaviour: whoever is nearest the middle.
    private func lookForMe(_ pixels: CVPixelBuffer, orientation o: CGImagePropertyOrientation, now: Double) {
        let since = lostSince ?? now
        lostSince = since
        let waited = now - since

        // Stop turning the stand after a while, but keep watching: I'll be picked up when I come back.
        if waited > giveUpAfter, !gaveUp {
            gaveUp = true
            publish(.lost, nil, nil, .hold, "Can't find you. Press 0 when you're in the picture.")
            voice.say("can't find you")
        }
        let interval = gaveUp ? 1.0 : scanEvery
        guard now - lastScan > interval else {
            publish(.lost, nil, nil, searchIntent(waited: waited, now: now), nil)
            return
        }
        lastScan = now

        guard let small = prep.render(pixels, crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     orientation: o, size: scanSize) else { return }
        let people = detectPeople(in: small)
        guard !people.isEmpty else {
            publish(.lost, nil, nil, searchIntent(waited: waited, now: now), nil)
            return
        }

        if book.isEmpty {
            // No colours to go on: nearest the middle, which is where I stand to press 0.
            let middle = CGPoint(x: 0.5, y: 0.5)
            if let r = people.min(by: { dist($0, middle) < dist($1, middle) }) {
                start(box: r, pose: nil, now: now, note: "Following (remote)", speak: "got you")
            }
            return
        }

        var best: (CGRect, Double)?
        for r in people {
            guard let s = signature(torso: torso(of: r), in: pixels, orientation: o) else { continue }
            let m = book.match(s)
            if best == nil || m > best!.1 { best = (r, m) }
        }
        if let best, best.1 >= acquireMatch {
            start(box: best.0, pose: nil, now: now, note: "Found you", speak: "got you")
        } else {
            publish(.lost, nil, nil, searchIntent(waited: waited, now: now), nil)
        }
    }

    /// Turn the stand slowly to look around, flipping direction so it stays near where it started
    /// (the stand has no idea which way it's pointing, so it has to come back by itself).
    private func searchIntent(waited: Double, now: Double) -> PanIntent {
        guard searchBySweeping, waited > sweepAfter, !gaveUp else { return .hold }
        if now - sweepFlipped > sweepFlip {
            sweepFlipped = now
            sweepDirection = -sweepDirection
        }
        return .sweep(sweepDirection)
    }

    private func start(box: CGRect, pose: Pose?, now: Double, note: String, speak: String) {
        target = Target(box: box, aim: pose?.hip ?? CGPoint(x: box.midX, y: box.midY),
                        pose: pose, seenAt: now)
        following = true
        lostSince = nil
        gaveUp = false
        colourMisses = 0
        lastColourCheck = now
        publish(.tracking, box, pose, .follow(x: box.midX, vx: 0), note)
        voice.say(speak)
    }

    // MARK: Enrolling (the tap)

    private func enrol(at tap: CGPoint, in pixels: CVPixelBuffer,
                       orientation o: CGImagePropertyOrientation, now: Double) {
        guard let small = prep.render(pixels, crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     orientation: o, size: scanSize) else { return }
        let people = detectPeople(in: small)
        let hit = people.filter { $0.contains(tap) }.min { $0.width * $0.height < $1.width * $1.height }
            ?? people.min { dist($0, tap) < dist($1, tap) }.flatMap { dist($0, tap) < 0.12 ? $0 : nil }

        guard let hit else {
            // Back to idle, not lost: there's nothing to find again, I just missed. This keeps the
            // "tap yourself" hint on screen instead of leaving the app looking like it's working.
            publish(.idle, nil, nil, .hold, "No one there — tap right on yourself")
            return
        }

        if let s = signature(torso: torso(of: hit), in: pixels, orientation: o) {
            book.enrol(s)
            DispatchQueue.main.async { self.enrolled = true }
            start(box: hit, pose: nil, now: now,
                  note: "Got you. Remote 0 finds you again.", speak: "got you")
        } else {
            start(box: hit, pose: nil, now: now, note: "Following", speak: "following")
        }
    }

    // MARK: Vision

    private struct Candidate {
        var box: CGRect
        var aim: CGPoint
        var pose: Pose?
        var confidence: Float
    }

    /// Pose detection on the small crop. `window` is the piece of the picture the crop came from,
    /// so results can be mapped back to whole-picture coordinates.
    private func poses(in buffer: CVPixelBuffer, mappedInto window: CGRect) -> [Candidate] {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
        try? handler.perform([poseRequest])
        let observations = (poseRequest as VNRequest).results?.compactMap { $0 as? VNHumanBodyPoseObservation } ?? []

        return observations.compactMap { ob -> Candidate? in
            guard ob.confidence >= poseConfidence else { return nil }
            let points = try? ob.recognizedPoints(.all)
            guard let points else { return nil }

            func joint(_ name: VNHumanBodyPoseObservation.JointName) -> PosePoint? {
                guard let p = points[name], p.confidence >= poseConfidence else { return nil }
                // Vision: normalized, bottom-left, inside the crop -> ours: top-left, whole picture
                return PosePoint(x: Double(window.minX + p.location.x * window.width),
                                 y: Double(window.minY + (1 - p.location.y) * window.height),
                                 c: Double(p.confidence))
            }
            let pose = Pose(sl: joint(.leftShoulder), sr: joint(.rightShoulder),
                            hl: joint(.leftHip), hr: joint(.rightHip),
                            al: joint(.leftAnkle), ar: joint(.rightAnkle),
                            nk: joint(.neck))
            guard let box = boxAround(pose) else { return nil }
            return Candidate(box: box,
                             aim: pose.hip ?? CGPoint(x: box.midX, y: box.midY),
                             pose: pose,
                             confidence: ob.confidence)
        }
    }

    /// A box around the joints we're sure about, with a little room on top for the head.
    private func boxAround(_ pose: Pose) -> CGRect? {
        let points = [pose.sl, pose.sr, pose.hl, pose.hr, pose.al, pose.ar, pose.nk]
            .compactMap { $0?.sure == true ? $0 : nil }
        guard points.count >= 3,
              let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return nil }
        let head = (maxY - minY) * 0.18
        let side = max(0.004, (maxX - minX) * 0.12)
        let r = CGRect(x: minX - side, y: minY - head, width: (maxX - minX) + side * 2,
                       height: (maxY - minY) + head)
        guard r.width > 0.004, r.height > 0.012, r.width * r.height < 0.6 else { return nil }
        return r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Plain person boxes, for the whole-picture scan. Cheaper than pose and all we need to decide
    /// who to look at more closely.
    private func detectPeople(in buffer: CVPixelBuffer) -> [CGRect] {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
        try? handler.perform([peopleRequest])
        let people = (peopleRequest as VNRequest).results?.compactMap { $0 as? VNDetectedObjectObservation } ?? []
        return people.map { ob in
            let b = ob.boundingBox                       // bottom-left -> top-left
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
    }

    // MARK: Colours

    private func signature(of candidate: Candidate, in pixels: CVPixelBuffer,
                           orientation o: CGImagePropertyOrientation) -> AppearanceSignature? {
        signature(torso: torso(of: candidate), in: pixels, orientation: o)
    }

    private func signature(torso rect: CGRect, in pixels: CVPixelBuffer,
                           orientation o: CGImagePropertyOrientation) -> AppearanceSignature? {
        guard rect.width > 0.002, rect.height > 0.004,
              let patch = prep.render(pixels, crop: rect, orientation: o, size: patchSize) else { return nil }
        return AppearanceSignature(bgra: patch)
    }

    /// Shoulders down to hips when we have joints, otherwise the upper middle of the box.
    /// Kept narrow on purpose: the less ice and boards in the patch, the more it's about my jacket.
    private func torso(of candidate: Candidate) -> CGRect {
        if let pose = candidate.pose, let s = pose.shoulder, let h = pose.hip, h.y > s.y {
            let span = pose.shoulderSpan.map { abs($0) } ?? Double(candidate.box.width) * 0.6
            let w = max(0.004, span * 0.7)
            return CGRect(x: s.x - w / 2, y: s.y + (h.y - s.y) * 0.1,
                          width: w, height: (h.y - s.y) * 0.8)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return torso(of: candidate.box)
    }

    private func torso(of box: CGRect) -> CGRect {
        CGRect(x: box.minX + box.width * 0.22, y: box.minY + box.height * 0.16,
               width: box.width * 0.56, height: box.height * 0.34)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    // MARK: Crops and bookkeeping

    /// A crop around `box`, `grow` times its height, shaped to match the detection buffer so the
    /// picture isn't stretched on the way in. Slides back inside the picture at the edges.
    private func cropRect(around box: CGRect, grow: Double) -> CGRect {
        let picture = prep.uprightSize
        var shape = Double(trackSize.width / trackSize.height)
        if picture.width > 0, picture.height > 0 {
            shape *= Double(picture.height / picture.width)      // pixels -> normalized
        }
        var h = min(1, max(0.12, Double(box.height) * grow))
        let w = min(1, h * shape)
        h = min(1, w / shape)

        var x = Double(box.midX) - w / 2
        var y = Double(box.midY) - h / 2
        x = min(max(0, x), 1 - w)
        y = min(max(0, y), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        hypot(r.midX - p.x, r.midY - p.y)
    }

    private func sendAspect() {
        guard !aspectSent else { return }
        let size = prep.uprightSize
        guard size.width > 0, size.height > 0 else { return }
        aspectSent = true
        let a = size.width / size.height
        DispatchQueue.main.async { self.aspect = a }
    }

    /// Just a message, without touching the box or the state (those belong to the main thread).
    private func say(_ shown: String, speak: String) {
        let from = currentEpoch
        DispatchQueue.main.async {
            guard from == self.latestEpoch() else { return }
            self.message = shown
        }
        voice.say(speak)
    }

    private func publish(_ state: State, _ box: CGRect?, _ pose: Pose?,
                         _ intent: PanIntent, _ message: String?) {
        let from = currentEpoch
        let aim = pose?.hip ?? box.map { CGPoint(x: $0.midX, y: $0.midY) }
        DispatchQueue.main.async {
            // a Stop that happened while we were working wins
            guard from == self.latestEpoch() else { return }
            self.state = state
            self.box = box
            self.aim = aim
            if let message { self.message = message }
            self.onUpdate?(TrackUpdate(box: box, pose: pose, intent: intent))
        }
    }

    private func latestEpoch() -> Int {
        lock.lock(); defer { lock.unlock() }
        return epoch
    }
}

/// Turns "how far off-centre is the skater" into a motor speed (-100...100).
///
/// Position alone isn't enough: Vision, Bluetooth and the servo together lag about a fifth of a
/// second, and a skater crossing the rink covers a lot of picture in that time, so a stand that
/// aims where they are always trails behind them. This aims where they're about to be.
struct PanController {
    var deadZone = 0.04        // ±4% of the picture width around the centre: no movement
    var fullSpeedAt = 0.22     // this far off-centre = full speed
    var maxSpeed = 100.0       // the "Turn speed" slider, 20...100
    var lead = 0.22            // seconds of lag in Vision + Bluetooth + servo
    private var smoothed = 0.0

    /// x and vx are normalized across the picture; vx is per second.
    mutating func speed(x: Double, vx: Double) -> Int {
        let v = max(-1.5, min(1.5, vx))
        let aim = min(1, max(0, x + v * lead))
        let error = aim - 0.5
        smoothed = smoothed * 0.35 + error * 0.65
        let off = abs(smoothed)
        guard off > deadZone else { return 0 }
        let k = min(1, (off - deadZone) / (fullSpeedAt - deadZone))
        return Int((smoothed > 0 ? 1 : -1) * k * maxSpeed)
    }

    mutating func relax() { smoothed = 0 }
}
