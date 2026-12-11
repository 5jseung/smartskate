import Foundation

/// Saves songs and sessions as JSON in the app's Documents folder.
final class Store: ObservableObject {
    @Published var songs: [Song] = []
    @Published var sessions: [Session] = []

    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let musicDir = docs.appendingPathComponent("Music", isDirectory: true)
    static let videoDir = docs.appendingPathComponent("Videos", isDirectory: true)
    static let trackDir = docs.appendingPathComponent("Tracks", isDirectory: true)
    private let songsURL = docs.appendingPathComponent("songs.json")
    private let sessionsURL = docs.appendingPathComponent("sessions.json")

    init() {
        for dir in [Store.musicDir, Store.videoDir, Store.trackDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        songs = load(songsURL) ?? []
        sessions = load(sessionsURL) ?? []
    }

    // MARK: Files

    private func load<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func songURL(_ song: Song) -> URL { musicDir.appendingPathComponent(song.fileName) }
    static func videoURL(_ session: Session) -> URL { videoDir.appendingPathComponent(session.videoFileName) }
    static func trackURL(_ fileName: String) -> URL { trackDir.appendingPathComponent(fileName) }

    // MARK: Songs

    func song(_ id: UUID?) -> Song? { songs.first { $0.id == id } }

    @discardableResult
    func importSong(from url: URL) throws -> Song {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fileName = UUID().uuidString + "." + url.pathExtension
        try FileManager.default.copyItem(at: url, to: Store.musicDir.appendingPathComponent(fileName))
        let song = Song(title: url.deletingPathExtension().lastPathComponent, fileName: fileName)
        songs.append(song)
        write(songs, to: songsURL)
        return song
    }

    func updateSong(_ song: Song) {
        guard let i = songs.firstIndex(where: { $0.id == song.id }) else { return }
        songs[i] = song
        write(songs, to: songsURL)
    }

    func deleteSong(_ song: Song) {
        try? FileManager.default.removeItem(at: Store.songURL(song))
        songs.removeAll { $0.id == song.id }
        write(songs, to: songsURL)
    }

    // MARK: Tracking logs

    /// Boxes and joints from while the session was recorded, about 30 a second.
    ///
    /// These live in their own file per session: sessions.json gets rewritten every time I label a
    /// moment, and a few megabytes of joints per session would make that slow and wear the flash
    /// for no reason. Sessions recorded before that change keep theirs inline.
    func track(for session: Session) -> [TrackSample] {
        if let inline = session.track { return inline }
        if let cached = trackCache[session.id] { return cached }
        guard let name = session.trackFile,
              let data = try? Data(contentsOf: Store.trackURL(name)),
              let samples = try? JSONDecoder().decode([TrackSample].self, from: data) else { return [] }
        trackCache[session.id] = samples
        return samples
    }

    /// Writes the log beside the video and points the session at it.
    func saveTrack(_ samples: [TrackSample], for session: inout Session) {
        guard !samples.isEmpty else { return }
        let name = session.id.uuidString + ".json"
        guard let data = try? JSONEncoder().encode(samples) else { return }
        try? data.write(to: Store.trackURL(name), options: .atomic)
        session.trackFile = name
        session.track = nil
        trackCache[session.id] = samples
    }

    private var trackCache: [UUID: [TrackSample]] = [:]

    // MARK: Sessions

    func session(_ id: UUID) -> Session? { sessions.first { $0.id == id } }

    func update(_ session: Session) {
        if let i = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[i] = session
        } else {
            sessions.append(session)
        }
        write(sessions, to: sessionsURL)
    }

    func updateMoment(_ moment: Moment, in sessionID: UUID) {
        guard var s = session(sessionID), let i = s.moments.firstIndex(where: { $0.id == moment.id }) else { return }
        s.moments[i] = moment
        update(s)
    }

    func deleteMoment(_ momentID: UUID, in sessionID: UUID) {
        guard var s = session(sessionID) else { return }
        s.moments.removeAll { $0.id == momentID }
        update(s)
    }

    // MARK: Library

    /// Every attempt labeled with this element, newest session first.
    func attempts(label: String) -> [Attempt] {
        sessions
            .sorted { $0.date > $1.date }
            .flatMap { s in
                s.moments.filter { $0.label == label }
                    .sorted { $0.time < $1.time }
                    .map { Attempt(session: s, moment: $0) }
            }
    }

    func attempt(_ ref: AttemptRef) -> Attempt? {
        guard let s = session(ref.sessionID), let m = s.moments.first(where: { $0.id == ref.momentID }) else { return nil }
        return Attempt(session: s, moment: m)
    }

    /// Label suggestion from the music: if earlier moments at the same point in the same song
    /// (within 3 s) were labeled, suggest the most common label.
    func suggestedLabel(for moment: Moment, in session: Session) -> String? {
        guard let songID = session.songID,
              let here = session.musicState(at: moment.time), here.playing else { return nil }
        var votes: [String: Int] = [:]
        for s in sessions where s.songID == songID {
            for m in s.moments where m.id != moment.id {
                guard let label = m.label, let st = s.musicState(at: m.time), st.playing else { continue }
                if abs(st.songTime - here.songTime) < 3 { votes[label, default: 0] += 1 }
            }
        }
        return votes.max { $0.value < $1.value }?.key
    }

    func deleteSession(_ session: Session) {
        try? FileManager.default.removeItem(at: Store.videoURL(session))
        if let name = session.trackFile {
            try? FileManager.default.removeItem(at: Store.trackURL(name))
        }
        trackCache[session.id] = nil
        sessions.removeAll { $0.id == session.id }
        write(sessions, to: sessionsURL)
    }
}
