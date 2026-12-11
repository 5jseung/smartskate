import Foundation

enum AttemptResult: String, Codable, CaseIterable, Identifiable {
    case clean, fell, unsure
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct MusicSection: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var start: Double
}

struct Song: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var fileName: String
    var sections: [MusicSection] = []
}

/// One line in the music log. videoTime = seconds since the first recorded frame.
struct MusicEvent: Codable, Hashable {
    var videoTime: Double
    var songTime: Double
    var playing: Bool
    var note: String
}

enum MomentSource: String, Codable {
    case manual, auto, remote
    case wrist   // old sessions only (from before the IR remote)
}

struct Moment: Codable, Identifiable, Hashable {
    var id = UUID()
    var time: Double
    var start: Double
    var end: Double
    var source: MomentSource
    var label: String?
    var result: AttemptResult?
    var hint: String? = nil   // auto-marking's guess: "jump", "spin" or "fall"
}

/// The elements I practice. The app never decides which one it was, I pick it.
enum Elements {
    static let all = ["Salchow", "Waltz", "Toe loop", "Flip", "Loop", "Lutz",
                      "Scratch spin", "Back spin", "Sit spin"]
}

/// Points at one moment in one session (for navigation).
struct AttemptRef: Hashable {
    var sessionID: UUID
    var momentID: UUID
}

/// One labeled moment plus the session it's from.
struct Attempt: Identifiable {
    let session: Session
    let moment: Moment
    var id: UUID { moment.id }
    var ref: AttemptRef { AttemptRef(sessionID: session.id, momentID: moment.id) }
}

struct Session: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var songID: UUID?
    var videoFileName: String
    var duration: Double = 0
    var events: [MusicEvent] = []
    var moments: [Moment] = []
    /// Tracking log. Old sessions keep it here; new ones put it in its own file, because with
    /// joints saved 30 times a second it's far too big to sit in sessions.json (see Store.track).
    var track: [TrackSample]? = nil
    var trackFile: String? = nil
}

struct MusicState {
    var songTime: Double
    var playing: Bool
}

extension Session {
    /// Which part of the song was playing at a given point in the video.
    func musicState(at t: Double) -> MusicState? {
        guard let last = events.last(where: { $0.videoTime <= t }) else { return nil }
        if last.playing {
            return MusicState(songTime: last.songTime + (t - last.videoTime), playing: true)
        }
        return MusicState(songTime: last.songTime, playing: false)
    }
}

func formatTime(_ seconds: Double) -> String {
    let t = max(0, Int(seconds.rounded(.down)))
    return String(format: "%d:%02d", t / 60, t % 60)
}
