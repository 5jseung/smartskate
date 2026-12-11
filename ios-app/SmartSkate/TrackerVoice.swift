import AVFoundation

/// Short spoken cues in the AirPods.
///
/// On the ice I can't see the phone's screen at all, so every message the record screen shows is
/// useless once I skate away. These are the same messages, spoken: whether it found me, lost me,
/// or grabbed the wrong skater. It mixes with the practice music instead of stopping it.
final class TrackerVoice {
    var enabled = true

    private let synth = AVSpeechSynthesizer()
    private var lastPhrase = ""
    private var lastAt: Date = .distantPast
    private let repeatGap: TimeInterval = 8      // don't say the same thing again within this
    private let anyGap: TimeInterval = 2         // ...or anything at all this soon after the last

    /// Safe to call from the tracker's queue: the talking itself happens on the main thread.
    func say(_ phrase: String) {
        guard enabled else { return }
        DispatchQueue.main.async { self.speak(phrase) }
    }

    private func speak(_ phrase: String) {
        let now = Date()
        if phrase == lastPhrase, now.timeIntervalSince(lastAt) < repeatGap { return }
        if now.timeIntervalSince(lastAt) < anyGap { return }
        lastPhrase = phrase
        lastAt = now

        let u = AVSpeechUtterance(string: phrase)
        u.rate = 0.55
        u.postUtteranceDelay = 0
        synth.speak(u)
    }

    /// Say it right now, ignoring the gap rules and the on/off switch (the music countdown uses this:
    /// "3", "2", "1" a second apart would otherwise be dropped).
    func sayNow(_ phrase: String) {
        DispatchQueue.main.async {
            let u = AVSpeechUtterance(string: phrase)
            u.rate = 0.5
            u.postUtteranceDelay = 0
            self.synth.speak(u)
            self.lastPhrase = phrase
            self.lastAt = Date()
        }
    }

    /// After a stop, so the next cue isn't held back by the gap rules.
    func reset() {
        DispatchQueue.main.async {
            self.lastPhrase = ""
            self.lastAt = .distantPast
            self.synth.stopSpeaking(at: .immediate)
        }
    }
}
