import AVKit
import SwiftUI

/// Every labeled attempt, grouped by element, across all sessions.
struct LibraryView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        List {
            ForEach(Elements.all, id: \.self) { e in
                let attempts = store.attempts(label: e)
                NavigationLink(value: Route.element(e)) {
                    HStack {
                        Text(e)
                        Spacer()
                        Text(summary(attempts))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Library")
    }

    private func summary(_ attempts: [Attempt]) -> String {
        guard !attempts.isEmpty else { return "No attempts yet" }
        let clean = attempts.filter { $0.moment.result == .clean }.count
        return "\(attempts.count) attempts · \(clean) clean"
    }
}

/// All attempts of one element. Tap to watch, or pick two to compare.
struct ElementView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var router: Router
    let element: String

    @State private var playing: AttemptRef?
    @State private var picked: [AttemptRef] = []
    @State private var comparing = false

    private var attempts: [Attempt] { store.attempts(label: element) }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let ref = playing, let a = store.attempt(ref) {
                    ClipPlayer(attempt: a, song: store.song(a.session.songID))
                        .id(ref)
                } else {
                    Text(attempts.isEmpty ? "No \(element) labeled yet." : "Tap an attempt to watch it.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .containerRelativeFrame(.vertical) { length, _ in length * 0.5 }

            List {
                Section {
                    Toggle("Pick two to compare", isOn: $comparing)
                        .onChange(of: comparing) { picked = [] }
                    if comparing {
                        Button("Compare side by side") {
                            router.path.append(.compare(picked[0], picked[1]))
                        }
                        .disabled(picked.count != 2)
                    }
                }
                Section("\(attempts.count) attempts") {
                    ForEach(attempts) { a in
                        Button { tap(a) } label: { row(a) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle(element)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ a: Attempt) -> some View {
        HStack {
            if comparing {
                Image(systemName: picked.contains(a.ref) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(picked.contains(a.ref) ? Color.blue : Color.secondary)
            }
            VStack(alignment: .leading) {
                Text(a.session.date.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(Color.primary)
                Text("at \(formatTime(a.moment.time))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let r = a.moment.result { ResultChip(result: r) }
        }
        .contentShape(Rectangle())
        .background(playing == a.ref && !comparing ? Color.blue.opacity(0.12) : Color.clear)
    }

    private func tap(_ a: Attempt) {
        if comparing {
            if let i = picked.firstIndex(of: a.ref) {
                picked.remove(at: i)
            } else if picked.count < 2 {
                picked.append(a.ref)
            }
        } else {
            playing = a.ref
        }
    }
}

/// Two attempts next to each other, both on repeat. Slow motion helps to see the take-off.
struct CompareView: View {
    @EnvironmentObject var store: Store
    let left: AttemptRef
    let right: AttemptRef
    @State private var slow = false
    @State private var restart = 0

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                side(left)
                side(right)
            }
            HStack {
                Toggle("Slow motion (½×)", isOn: $slow).fixedSize()
                Spacer()
                Button("Start both again") { restart += 1 }
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func side(_ ref: AttemptRef) -> some View {
        if let a = store.attempt(ref) {
            VStack(spacing: 4) {
                ClipPlayer(attempt: a, song: nil, withMusic: false, slow: slow)
                    .id("\(ref.momentID)-\(restart)")
                HStack {
                    Text("\(a.moment.label ?? "") · \(a.session.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                    if let r = a.moment.result { ResultChip(result: r) }
                }
            }
        } else {
            Text("Attempt not found").foregroundStyle(.secondary)
        }
    }
}

/// Plays one moment's clip on repeat.
struct ClipPlayer: View {
    let attempt: Attempt
    var slow = false
    @StateObject private var synced: SyncedPlayer

    init(attempt: Attempt, song: Song?, withMusic: Bool = true, slow: Bool = false) {
        self.attempt = attempt
        self.slow = slow
        _synced = StateObject(wrappedValue: SyncedPlayer(session: attempt.session, song: song, withMusic: withMusic))
    }

    var body: some View {
        VideoPlayer(player: synced.player)
            .onAppear {
                let m = attempt.moment
                synced.play(range: m.start...max(m.start, m.end), loop: true, rate: slow ? 0.5 : 1)
            }
            .onChange(of: slow) { synced.setRate(slow ? 0.5 : 1) }
            .onDisappear { synced.pause() }
    }
}
