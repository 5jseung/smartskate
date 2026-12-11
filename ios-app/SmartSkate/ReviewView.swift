import AVKit
import SwiftUI

/// After a session: watch it with the music rebuilt from the log, and label the moments.
struct ReviewView: View {
    @EnvironmentObject var store: Store
    let sessionID: UUID
    @StateObject private var synced: SyncedPlayer
    @State private var selected: UUID?
    @State private var highlights = false
    @State private var highlightIndex = 0

    init(session: Session, song: Song?) {
        sessionID = session.id
        _synced = StateObject(wrappedValue: SyncedPlayer(session: session, song: song))
    }

    private var session: Session? { store.session(sessionID) }
    private var moments: [Moment] { (session?.moments ?? []).sorted { $0.time < $1.time } }
    private var selectedMoment: Moment? { moments.first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                VideoPlayer(player: synced.player)
                TimelineBar(duration: session?.duration ?? 0,
                            events: session?.events ?? [],
                            moments: moments,
                            current: synced.currentTime) { t in
                    stopHighlights()
                    synced.clearRange()
                    synced.seek(t)
                }
                .frame(height: 28)
                .padding(.horizontal)
                HStack {
                    Text("Gray = music · orange = not labeled · blue = labeled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(highlights ? "Stop highlights" : "Play highlights") {
                        highlights ? stopHighlights() : startHighlights()
                    }
                    .font(.caption)
                    .disabled(moments.isEmpty)
                }
                .padding(.horizontal)
                if let s = session, let score = trackingScore(of: store.track(for: s)) {
                    Text("Tracked \(formatTime(score.tracked)) of \(formatTime(session?.duration ?? 0)) · in the middle 40% for \(Int(score.centred * 100))% of that")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 8)

            momentsPanel
                .containerRelativeFrame(.vertical) { length, _ in length * 0.42 }
        }
        .navigationTitle(session?.date.formatted(date: .abbreviated, time: .shortened) ?? "Session")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { synced.pause() }
    }

    private var momentsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let m = selectedMoment, let session {
                    MomentEditor(moment: m,
                                 suggestion: store.suggestedLabel(for: m, in: session),
                                 onChange: { store.updateMoment($0, in: sessionID) },
                                 onDelete: {
                                     selected = nil
                                     synced.clearRange()
                                     store.deleteMoment(m.id, in: sessionID)
                                 })
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }

                Text("Moments (\(moments.count))").font(.headline).padding(.top, 4)
                if moments.isEmpty {
                    Text("No moments. Press Mark (or CH on the remote) while recording. Jumps, spins and falls are also marked automatically when the stand is following you.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(moments) { m in
                    Button { select(m) } label: {
                        MomentRow(moment: m)
                            .padding(8)
                            .background(m.id == selected ? Color.blue.opacity(0.15) : Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
    }

    /// Tap a moment: its clip plays on repeat while I label it.
    private func select(_ m: Moment) {
        stopHighlights()
        selected = m.id
        synced.play(range: m.start...max(m.start, m.end), loop: true)
    }

    // MARK: Highlights: every moment's clip, one after another, skipping the dead time

    private func startHighlights() {
        highlights = true
        highlightIndex = 0
        playNextHighlight()
    }

    private func playNextHighlight() {
        guard highlights, highlightIndex < moments.count else {
            stopHighlights()
            return
        }
        let m = moments[highlightIndex]
        selected = m.id
        synced.play(range: m.start...max(m.start, m.end), loop: false) {
            highlightIndex += 1
            playNextHighlight()
        }
    }

    private func stopHighlights() {
        guard highlights else { return }
        highlights = false
        synced.clearRange()
        synced.pause()
    }
}

struct MomentRow: View {
    let moment: Moment

    private var icon: String {
        switch moment.source {
        case .manual: return "hand.tap"
        case .remote, .wrist: return "av.remote"
        case .auto: return "wand.and.stars"
        }
    }

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(moment.label ?? "Not labeled")
                    .foregroundStyle(moment.label == nil ? Color.orange : Color.primary)
                Text(formatTime(moment.time) + (moment.hint.map { " · looks like a \($0)" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let r = moment.result { ResultChip(result: r) }
        }
        .contentShape(Rectangle())
    }
}

struct ResultChip: View {
    let result: AttemptResult

    var body: some View {
        let color: Color = result == .clean ? .green : (result == .fell ? .red : .gray)
        Text(result.title)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Pick the element and the result for one moment.
struct MomentEditor: View {
    let moment: Moment
    let suggestion: String?
    var onChange: (Moment) -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("At \(formatTime(moment.time))").font(.headline)
            if let hint = moment.hint {
                Text("Auto-marked, looks like a \(hint)").font(.caption).foregroundStyle(.secondary)
            }
            if let s = suggestion, moment.label != s {
                Button { set(label: s) } label: {
                    Label("Suggested: \(s)", systemImage: "music.note")
                }
                .buttonStyle(.bordered)
                .font(.caption)
                Text("Same point in the music as an earlier \(s)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82))], spacing: 6) {
                ForEach(Elements.all, id: \.self) { e in
                    Button { set(label: moment.label == e ? nil : e) } label: {
                        Text(e).font(.caption).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(moment.label == e ? .blue : .gray)
                }
            }
            Picker("Result", selection: Binding(
                get: { moment.result },
                set: { r in
                    var m = moment
                    m.result = r
                    onChange(m)
                })) {
                Text("–").tag(AttemptResult?.none)
                ForEach(AttemptResult.allCases) { r in
                    Text(r.title).tag(Optional(r))
                }
            }
            .pickerStyle(.segmented)
            Button("Delete this moment", role: .destructive, action: onDelete)
                .font(.caption)
        }
    }

    private func set(label: String?) {
        var m = moment
        m.label = label
        onChange(m)
    }
}

struct TimelineBar: View {
    let duration: Double
    let events: [MusicEvent]
    let moments: [Moment]
    let current: Double
    var onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x: (Double) -> CGFloat = { t in duration > 0 ? CGFloat(t / duration) * w : 0 }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.25)).frame(height: 8)
                ForEach(events.indices, id: \.self) { i in
                    Rectangle().fill(Color.gray).frame(width: 2, height: 16)
                        .offset(x: x(events[i].videoTime))
                }
                ForEach(moments) { m in
                    Circle().fill(m.label == nil ? Color.orange : Color.blue)
                        .frame(width: 10, height: 10)
                        .offset(x: x(m.time) - 5)
                }
                Rectangle().fill(Color.red).frame(width: 2, height: 24)
                    .offset(x: x(current))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                guard w > 0 else { return }
                onSeek(max(0, min(duration, Double(v.location.x / w) * duration)))
            })
        }
    }
}
