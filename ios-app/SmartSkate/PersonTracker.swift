import AVFoundation
import QuartzCore
import Vision

/// Follows one skater, picked by tapping them in the preview.
/// Runs Apple Vision on its own queue, about 15 times a second, so recording never waits for it.
///
/// Boxes are normalized 0...1 with the origin at the TOP-left (same as SwiftUI).
/// Vision uses bottom-left, so we flip y when going in and out.
final class PersonTracker: ObservableObject {
    enum State: Equatable { case idle, tracking, lost }

    @Published private(set) var state: State = .idle
    @Published private(set) var box: CGRect?
    @Published private(set) var message = "Tap yourself to start following"
    /// Width / height of the camera picture, so the overlay lines up with the preview.
    @Published private(set) var aspect: CGFloat = 9.0 / 16.0

    /// Called on the main thread after every tracked frame. nil = not tracking right now.
    var onUpdate: ((CGRect?) -> Void)?

    /// Camera frames arrive sideways; the phone is upright, so the picture is turned right.
    /// Vision then gives boxes in the upright picture, matching the portrait preview.
    /// The front camera's preview is mirrored like a mirror, so its boxes are mirrored too.
    private var orientation: CGImagePropertyOrientation {
        lock.lock(); defer { lock.unlock() }
        return mirrored ? .leftMirrored : .right
    }
    private var mirrored = false

    /// true = front (selfie) camera. Resets the tracking.
    func setMirrored(_ m: Bool) {
        lock.lock(); mirrored = m; aspectSent = false; lock.unlock()
        reset()
    }

    // Tuning
    private let minConfidence: Float = 0.3   // below this we treat the target as lost
    private let rate: Double = 15            // tracking runs per second
    private let giveUpAfter: Double = 10     // seconds lost before asking for a new tap

    private let queue = DispatchQueue(label: "tracker")
    private let lock = NSLock()
    private var busy = false
    private var lastRun: Double = 0
    private var pendingTap: CGPoint?
    private var resetRequested = false
    private var pendingCentral = false
    private var epoch = 0                    // goes up on every reset; results from before a reset are ignored

    // Only touched on `queue`
    private var sequence = VNSequenceRequestHandler()
    private var request: VNTrackObjectRequest?
    private var lastGood: CGRect?            // Vision coords
    private var lostSince: Double?
    private var lastSearch: Double = 0
    private var weakFrames = 0
    private var aspectSent = false

    // MARK: Called from the UI

    /// p is where the user tapped, normalized, top-left origin.
    func pick(at p: CGPoint) {
        lock.lock(); pendingTap = p; lock.unlock()
    }

    /// Remote "0": follow whoever is nearest the middle of the picture (for when I'm on the ice
    /// and can't tap the screen). If nobody is found, nothing changes.
    func pickCentral() {
        lock.lock(); pendingTap = nil; pendingCentral = true; lock.unlock()
    }

    func reset() {
        lock.lock(); pendingTap = nil; pendingCentral = false; resetRequested = true; epoch += 1; lock.unlock()
        box = nil
        state = .idle
        message = "Tap yourself to start following"
    }

    // MARK: Called for every camera frame (camera queue)

    func process(_ sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        lock.lock()
        if busy || now - lastRun < 1.0 / rate { lock.unlock(); return }
        busy = true
        lastRun = now
        let tap = pendingTap
        pendingTap = nil
        let central = pendingCentral
        pendingCentral = false
        let doReset = resetRequested
        resetRequested = false
        let myEpoch = epoch
        lock.unlock()

        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            lock.lock(); busy = false; lock.unlock()
            return
        }
        queue.async {
            self.step(pixels, tap: tap, central: central, reset: doReset, now: now, epoch: myEpoch)
            self.lock.lock(); self.busy = false; self.lock.unlock()
        }
    }

    // MARK: Tracking (tracker queue)

    private var currentEpoch = 0

    private func step(_ pixels: CVPixelBuffer, tap: CGPoint?, central: Bool, reset: Bool, now: Double, epoch: Int) {
        currentEpoch = epoch
        if !aspectSent {
            let w = CGFloat(CVPixelBufferGetWidth(pixels)), h = CGFloat(CVPixelBufferGetHeight(pixels))
            let a = (orientation == .right || orientation == .left) ? h / w : w / h
            aspectSent = true
            DispatchQueue.main.async { self.aspect = a }
        }
        if reset {
            request = nil
            lastGood = nil
            lostSince = nil
        }

        if let tap {
            pickPerson(near: tap, in: pixels, now: now)
            return
        }
        if central {
            let middle = CGPoint(x: 0.5, y: 0.5)
            if let r = detectPeople(in: pixels).min(by: { distance($0, middle) < distance($1, middle) }) {
                startTracking(r, now: now)
                publish(.tracking, box: r, message: "Following (remote)")
                return
            }
            DispatchQueue.main.async { self.message = "Remote: no one found, try again" }
        }

        guard let request else {
            if lastGood != nil, lostSince != nil { searchAgain(in: pixels, now: now) }
            return
        }

        var found: VNDetectedObjectObservation?
        do {
            try sequence.perform([request], on: pixels, orientation: orientation)
            // VNRequest's results, cast down: spelling the type out avoids a compiler crash
            found = (request as VNRequest).results?.first as? VNDetectedObjectObservation
        } catch {
            found = nil
        }

        if let found, found.confidence >= minConfidence, isSensible(found.boundingBox) {
            request.inputObservation = found
            lastGood = found.boundingBox
            lostSince = nil
            weakFrames = 0
            publish(.tracking, box: found.boundingBox, message: "Following")
        } else if let found, weakFrames < 3, isSensible(found.boundingBox) {
            // One or two shaky frames (blur while the stand turns) are normal. Keep going quietly.
            request.inputObservation = found
            weakFrames += 1
        } else {
            weakFrames = 0
            // Lost: stop the motor right away and look for the same person near the last spot.
            self.request = nil
            lostSince = now
            publish(.lost, box: nil, message: "Lost you, looking near the last spot…")
        }
    }

    /// Tap: find the person under the finger. If Vision can't see a person there
    /// (too far away, too small), follow a skater-sized box around the tap instead.
    private func pickPerson(near tap: CGPoint, in pixels: CVPixelBuffer, now: Double) {
        let p = CGPoint(x: tap.x, y: 1 - tap.y)   // to Vision coords
        let people = detectPeople(in: pixels)
        let hit = people.filter { $0.contains(p) }.min { $0.width * $0.height < $1.width * $1.height }
            ?? people.min { distance($0, p) < distance($1, p) }.flatMap { distance($0, p) < 0.1 ? $0 : nil }

        let start: CGRect
        let note: String
        if let hit {
            start = hit
            note = "Following"
        } else {
            let w: CGFloat = 0.09, h: CGFloat = 0.10   // skater-sized in the tall picture
            start = CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            note = "No person found there, following that spot"
        }
        startTracking(start, now: now)
        publish(.tracking, box: start, message: note)
    }

    /// While lost: every half second, look for exactly one person close to where we lost them.
    private func searchAgain(in pixels: CVPixelBuffer, now: Double) {
        guard let last = lastGood, let since = lostSince else { return }
        if now - since > giveUpAfter {
            lastGood = nil
            lostSince = nil
            publish(.lost, box: nil, message: "Lost you. Tap yourself again.")
            return
        }
        guard now - lastSearch > 0.5 else { return }
        lastSearch = now

        let centre = CGPoint(x: last.midX, y: last.midY)
        let candidates = detectPeople(in: pixels).filter { r in
            distance(r, centre) < 0.15 && r.height > last.height * 0.5 && r.height < last.height * 2
        }
        // Two or more people nearby: don't guess, someone might be crossing.
        if candidates.count == 1, let r = candidates.first {
            startTracking(r, now: now)
            publish(.tracking, box: r, message: "Found you again")
        }
    }

    private func startTracking(_ rect: CGRect, now: Double) {
        let obs = VNDetectedObjectObservation(boundingBox: rect)
        let r = VNTrackObjectRequest(detectedObjectObservation: obs)
        r.trackingLevel = .accurate
        request = r
        sequence = VNSequenceRequestHandler()
        lastGood = rect
        lostSince = nil
        weakFrames = 0
    }

    private func detectPeople(in pixels: CVPixelBuffer) -> [CGRect] {
        let req = VNDetectHumanRectanglesRequest()
        req.upperBodyOnly = false
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: orientation)
        try? handler.perform([req])
        let people = (req as VNRequest).results?.compactMap { $0 as? VNDetectedObjectObservation } ?? []
        return people.map { $0.boundingBox }
    }

    /// Throw away boxes that obviously went wrong (grew to fill the screen, or shrank to nothing).
    private func isSensible(_ r: CGRect) -> Bool {
        r.width * r.height < 0.5 && r.width > 0.005 && r.height > 0.01
    }

    private func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        hypot(r.midX - p.x, r.midY - p.y)
    }

    private func publish(_ state: State, box: CGRect?, message: String) {
        // Vision (bottom-left) -> top-left
        let flipped = box.map { CGRect(x: $0.minX, y: 1 - $0.maxY, width: $0.width, height: $0.height) }
        let from = currentEpoch
        DispatchQueue.main.async {
            // a reset (Stop following) that happened while we were working wins
            guard from == self.latestEpoch() else { return }
            self.state = state
            self.box = flipped
            self.message = message
            self.onUpdate?(flipped)
        }
    }

    private func latestEpoch() -> Int {
        lock.lock(); defer { lock.unlock() }
        return epoch
    }
}

/// Turns "how far off-centre is the skater" into a motor speed (-100...100).
/// Further from the middle = faster, up to the max. A small dead zone in the
/// middle so the stand doesn't twitch all the time.
struct PanController {
    var deadZone = 0.06        // ±6% of the picture width around the centre: no movement
    var fullSpeedAt = 0.30     // this far off-centre = full speed
    var maxSpeed = 100.0       // the "Turn speed" slider, 20...100
    private var smoothed = 0.0

    mutating func speed(for box: CGRect?) -> Int {
        guard let box else {
            smoothed = 0
            return 0
        }
        let error = Double(box.midX) - 0.5          // + = skater is right of centre
        smoothed = smoothed * 0.5 + error * 0.5     // takes the edge off jittery boxes
        let off = abs(smoothed)
        guard off > deadZone else { return 0 }
        let k = min(1, (off - deadZone) / (fullSpeedAt - deadZone))
        return Int((smoothed > 0 ? 1 : -1) * k * maxSpeed)
    }
}

/// Box positions saved while recording (about 15 per second).
/// Used for the "kept in the middle" score now, and for auto-marking jumps later.
struct TrackSample: Codable, Hashable {
    var t: Double    // video time
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

final class TrackLog {
    private(set) var samples: [TrackSample] = []
    func reset() { samples = [] }
    func add(_ box: CGRect, at t: Double) {
        samples.append(TrackSample(t: t, x: box.minX, y: box.minY, w: box.width, h: box.height))
    }
}

extension Session {
    /// (seconds the skater was tracked, fraction of that time they were in the middle 40% of the picture)
    var trackingScore: (tracked: Double, centred: Double)? {
        guard let track, track.count > 1 else { return nil }
        var tracked = 0.0, centred = 0.0
        for (a, b) in zip(track, track.dropFirst()) {
            let gap = b.t - a.t
            guard gap > 0, gap < 0.5 else { continue }   // a bigger gap means we lost them in between
            tracked += gap
            if abs(a.x + a.w / 2 - 0.5) <= 0.2 { centred += gap }
        }
        guard tracked > 0 else { return nil }
        return (tracked, centred / tracked)
    }
}
