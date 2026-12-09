import SwiftUI

/// Camera preview + music buttons + Mark + stand controls. One continuous recording from Record to Stop.
/// Tap yourself in the preview and the stand turns to keep you in the middle.
struct RecordView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var router: Router
    @StateObject private var camera = CameraRecorder()
    @StateObject private var music = MusicEngine()
    @StateObject private var tracker = PersonTracker()
    @StateObject private var stand = StandLink()

    @AppStorage("follow") private var follow = true
    @AppStorage("turnSpeed") private var turnSpeed = 60.0
    @AppStorage("reverseStand") private var reverseStand = false
    @State private var controller = PanController()
    @State private var trackLog = TrackLog()

    @State private var songID: UUID?
    @State private var draft: Session?
    @State private var marks: [Moment] = []
    @State private var elapsed: Double = 0
    @State private var saving = false
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var song: Song? { store.song(songID) }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                CameraPreview(session: camera.session)
                trackingOverlay
                if camera.isRecording {
                    Label(formatTime(elapsed), systemImage: "circle.fill")
                        .foregroundStyle(.red)
                        .padding(8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding()
                }
                if let e = camera.error {
                    Text(e).foregroundStyle(.white).padding().background(.red).padding()
                }
                VStack {
                    Spacer()
                    Text("\(tracker.message) · \(stand.status)")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(8)
                }
                .allowsHitTesting(false)
            }
            controls.frame(width: 260)
        }
        .navigationBarBackButtonHidden(camera.isRecording || saving)
        .task {
            await camera.configure()
            let cam = camera
            music.videoClock = { cam.currentVideoTime() }
            let t = tracker
            camera.onFrame = { buffer in t.process(buffer) }
            tracker.onUpdate = { box in handleTrack(box) }
            stand.reversed = reverseStand
            stand.start()
            stand.onRemote = { handleRemote($0) }
            if songID == nil {
                songID = store.songs.first?.id
                loadSong()
            }
        }
        .onChange(of: songID) { loadSong() }
        .onChange(of: reverseStand) { stand.reversed = reverseStand }
        .onReceive(timer) { _ in
            if camera.isRecording { elapsed = camera.currentVideoTime() ?? 0 }
        }
        .onDisappear {
            stand.stop()
            stand.onRemote = nil
            camera.onFrame = nil
            tracker.onUpdate = nil
            tracker.reset()
            music.stopPlayback()
            camera.shutdown()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var controls: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker("Music", selection: $songID) {
                    Text("No music").tag(UUID?.none)
                    ForEach(store.songs) { s in
                        Text(s.title).tag(Optional(s.id))
                    }
                }
                .pickerStyle(.menu)
                .disabled(camera.isRecording)

                if let song {
                    HStack {
                        Button { music.togglePlay() } label: {
                            Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        Button { music.repeatSection() } label: {
                            Image(systemName: "gobackward")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                    .buttonStyle(.bordered)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 56))]) {
                        ForEach(song.sections.sorted { $0.start < $1.start }) { s in
                            Button(s.name) { music.playSection(s) }
                                .frame(minHeight: 44)
                                .buttonStyle(.bordered)
                                .tint(music.currentSection?.id == s.id ? .blue : .gray)
                        }
                    }
                }

                standControls

                Button { mark(from: .manual) } label: {
                    Label("Mark", systemImage: "flag.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(!camera.isRecording)

                if camera.isRecording {
                    Text("\(marks.count) marked").font(.caption).foregroundStyle(.secondary)
                }

                Button { camera.isRecording ? stop() : start() } label: {
                    Text(saving ? "Saving…" : (camera.isRecording ? "Stop" : "Record"))
                        .bold()
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(saving)
            }
            .padding()
        }
    }

    // MARK: Stand

    private var standControls: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(stand.status)
                    .font(.caption)
                    .foregroundStyle(stand.connected ? Color.green : Color.secondary)
                Toggle("Follow me", isOn: $follow)
                HStack {
                    jogButton(-50, icon: "chevron.left")
                    jogButton(50, icon: "chevron.right")
                }
                Text("Turn speed \(Int(turnSpeed))%").font(.caption)
                Slider(value: $turnSpeed, in: 20...100, step: 10)
                Toggle("Reverse motor", isOn: $reverseStand)
                if tracker.state != .idle {
                    Button("Stop following") {
                        tracker.reset()
                        controller = PanController()
                        stand.setAuto(0)
                    }
                }
            }
        } label: {
            Text("Stand")
        }
    }

    /// Hold to turn the stand by hand (aiming before you start).
    private func jogButton(_ speed: Int, icon: String) -> some View {
        Image(systemName: icon)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in stand.jog = speed }
                .onEnded { _ in stand.jog = 0 })
    }

    /// Box around the skater, two faint lines for the middle 40%, and tap-to-pick.
    private var trackingOverlay: some View {
        GeometryReader { geo in
            let frame = fitted(aspect: tracker.aspect, in: geo.size)
            ZStack {
                ForEach([0.3, 0.7], id: \.self) { x in
                    Rectangle()
                        .fill(Color.white.opacity(0.3))
                        .frame(width: 1, height: frame.height)
                        .position(x: frame.minX + frame.width * x, y: frame.midY)
                }
                if let b = tracker.box {
                    Rectangle()
                        .stroke(tracker.state == .tracking ? Color.green : Color.yellow, lineWidth: 3)
                        .frame(width: b.width * frame.width, height: b.height * frame.height)
                        .position(x: frame.minX + b.midX * frame.width,
                                  y: frame.minY + b.midY * frame.height)
                }
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        guard frame.width > 0, frame.height > 0 else { return }
                        let p = CGPoint(x: (location.x - frame.minX) / frame.width,
                                        y: (location.y - frame.minY) / frame.height)
                        guard (0...1).contains(p.x), (0...1).contains(p.y) else { return }
                        controller = PanController()
                        tracker.pick(at: p)
                    }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// Where the camera picture actually sits inside the preview (it's letterboxed).
    private func fitted(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        if size.width / size.height > aspect {
            let w = size.height * aspect
            return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
        } else {
            let h = size.width / aspect
            return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
        }
    }

    /// Every tracked frame: work out the motor speed, and save the box if recording.
    private func handleTrack(_ box: CGRect?) {
        controller.maxSpeed = turnSpeed
        let speed = controller.speed(for: box)
        stand.setAuto(follow ? speed : 0)
        if let box, camera.isRecording, let t = camera.currentVideoTime() {
            trackLog.add(box, at: t)
        }
    }

    private func loadSong() {
        if let song { music.load(song) } else { music.unload() }
    }

    private func start() {
        let s = Session(date: Date(), songID: songID, videoFileName: UUID().uuidString + ".mov")
        draft = s
        marks = []
        trackLog.reset()
        elapsed = 0
        camera.startRecording(to: Store.videoURL(s))
        music.startLog()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    // Press Mark right after an element: the clip covers 5 s before to 1 s after.
    private func mark(from source: MomentSource = .manual) {
        let t = camera.currentVideoTime() ?? 0
        marks.append(Moment(time: t, start: max(0, t - 5), end: t + 1, source: source))
    }

    /// IR remote buttons (via the stand).
    private func handleRemote(_ command: RemoteCommand) {
        switch command {
        case .playPause: music.togglePlay()
        case .mark: if camera.isRecording { mark(from: .remote) }
        case .repeatSection: music.repeatSection()
        case .previousSection: if let song { music.previousSection(in: song) }
        case .nextSection: if let song { music.nextSection(in: song) }
        case .restartSong: music.restartSong()
        case .section(let n):
            guard let song else { return }
            let sections = song.sections.sorted { $0.start < $1.start }
            if n >= 1 && n <= sections.count { music.playSection(sections[n - 1]) }
        }
    }

    private func stop() {
        guard let base = draft else { return }
        saving = true
        Task {
            var s = base
            let duration = await camera.stopRecording()
            s.events = music.endLog()
            s.track = trackLog.samples.isEmpty ? nil : trackLog.samples
            music.stopPlayback()
            s.duration = duration
            // Auto-marking: jumps, spins and falls from the tracking box.
            // Skip anything within 2 s of a mark I made myself.
            let auto = AutoMarker.find(in: s.track ?? [])
                .filter { f in !marks.contains { abs($0.time - f.time) < 2 } }
                .map { f in Moment(time: f.time, start: max(0, f.start), end: f.end, source: .auto, hint: f.hint) }
            s.moments = (marks + auto).sorted { $0.time < $1.time }.map { m in
                var m = m
                m.end = max(m.start, min(m.end, duration - 0.1))
                return m
            }
            store.update(s)
            draft = nil
            saving = false
            UIApplication.shared.isIdleTimerDisabled = false
            if !router.path.isEmpty { router.path.removeLast() }
            router.path.append(.review(s.id))
        }
    }
}
