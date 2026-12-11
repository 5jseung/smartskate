import SwiftUI

/// Portrait: camera picture on top, music buttons + Mark + Record at the bottom, stand settings behind the
/// slider button. One continuous recording from Record to Stop.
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
    @AppStorage("frontCamera") private var frontCamera = false
    @AppStorage("voiceCues") private var voiceCues = true
    @AppStorage("sweepToSearch") private var sweepToSearch = true
    @State private var delayArmed = false      // 100+ pressed: the next music button waits 3 s
    @State private var delayArmedAt = Date.distantPast
    @State private var countdownTask: Task<Void, Never>?
    @State private var countdownLeft: Int?
    /// How fast the stand turns while looking around for me.
    private let sweepSpeed = 30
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
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                CameraPreview(session: camera.session)
                    .id(camera.configGeneration)
                trackingOverlay
                topBar
            }
            bottomBar
        }
        .background(Color.black)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(camera.isRecording || saving)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
                .presentationDetents([.medium, .large])
        }
        .task {
            camera.useFront = frontCamera
            tracker.setMirrored(frontCamera)
            await camera.configure()
            let cam = camera
            music.videoClock = { cam.currentVideoTime() }
            let t = tracker
            camera.onFrame = { buffer in t.process(buffer) }
            tracker.onUpdate = { update in handleTrack(update) }
            tracker.voice.enabled = voiceCues
            tracker.searchBySweeping = sweepToSearch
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
        .onChange(of: voiceCues) { tracker.voice.enabled = voiceCues }
        .onChange(of: sweepToSearch) { tracker.searchBySweeping = sweepToSearch }
        .onChange(of: frontCamera) {
            camera.switchCamera(front: frontCamera)
            tracker.setMirrored(frontCamera)
            controller.relax()
            stand.setAuto(0)
        }
        .onReceive(timer) { _ in
            if camera.isRecording { elapsed = camera.currentVideoTime() ?? 0 }
        }
        .onDisappear {
            cancelCountdown()
            delayArmed = false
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

    /// Recording time, tracking + stand status, camera errors.
    private var topBar: some View {
        VStack(spacing: 6) {
            if camera.isRecording {
                Label(formatTime(elapsed), systemImage: "circle.fill")
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
            }
            if delayArmed && countdownLeft == nil {
                Label("Next button waits 3 s", systemImage: "timer")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.orange.opacity(0.8), in: Capsule())
            }
            if let n = countdownLeft {
                Text("\(n)")
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 96, height: 96)
                    .background(.black.opacity(0.6), in: Circle())
            }
            Text("\(tracker.message) · \(stand.status)")
                .font(.caption)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.black.opacity(0.6), in: Capsule())
            if let e = camera.error {
                Text(e).foregroundStyle(.white).padding().background(.red)
            }
        }
        .padding(.top, 8)
        .allowsHitTesting(false)
    }

    /// Sections, then ◀ play repeat Mark ▶, then Record.
    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let song, !song.sections.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(song.sections.sorted { $0.start < $1.start }) { s in
                            Button(s.name) { music.playSection(s) }
                                .frame(minWidth: 44, minHeight: 36)
                                .buttonStyle(.bordered)
                                .tint(music.currentSection?.id == s.id ? .blue : .gray)
                        }
                    }
                    .padding(.horizontal)
                }
            }

            HStack(spacing: 10) {
                jogButton(-50, icon: "chevron.left")
                Button { music.togglePlay() } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(song == nil)
                Button { music.repeatSection() } label: {
                    Image(systemName: "gobackward")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(song == nil)
                Button { mark(from: .manual) } label: {
                    Image(systemName: "flag.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(!camera.isRecording)
                jogButton(50, icon: "chevron.right")
            }
            .padding(.horizontal)

            ZStack {
                HStack {
                    Text(camera.isRecording ? "\(marks.count) marked" : (song?.title ?? "No music"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 110, alignment: .leading)
                    Spacer()
                    Text(saving ? "Saving…" : "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                Button { camera.isRecording ? stop() : start() } label: {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 72, height: 72)
                        if camera.isRecording {
                            RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: 30, height: 30)
                        } else {
                            Circle().fill(Color.red).frame(width: 58, height: 58)
                        }
                    }
                }
                .disabled(saving)
                .accessibilityLabel(camera.isRecording ? "Stop" : "Record")
            }
        }
        .padding(.vertical, 10)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Settings (music + stand)

    @State private var showSettings = false

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Music") {
                    Picker("Song", selection: $songID) {
                        Text("No music").tag(UUID?.none)
                        ForEach(store.songs) { s in
                            Text(s.title).tag(Optional(s.id))
                        }
                    }
                    .disabled(camera.isRecording)
                }
                Section {
                    Text(stand.status)
                        .foregroundStyle(stand.connected ? Color.green : Color.secondary)
                    Toggle("Follow me", isOn: $follow)
                    VStack(alignment: .leading) {
                        Text("Turn speed \(Int(turnSpeed))%")
                        Slider(value: $turnSpeed, in: 20...100, step: 10)
                    }
                    Toggle("Reverse motor", isOn: $reverseStand)
                    Toggle("Look around when lost", isOn: $sweepToSearch)
                    Toggle("Say it in my AirPods", isOn: $voiceCues)
                    Toggle("Selfie camera (for testing)", isOn: $frontCamera)
                        .disabled(camera.isRecording)
                    if tracker.state != .idle {
                        Button("Stop following") {
                            tracker.stopFollowing()
                            controller.relax()
                            stand.setAuto(0)
                        }
                    }
                    if tracker.enrolled {
                        Button("Forget what I look like", role: .destructive) {
                            tracker.forget()
                            controller.relax()
                            stand.setAuto(0)
                        }
                    }
                } header: {
                    Text("Stand")
                } footer: {
                    Text("Tap yourself in the camera picture once, at the stand, before you skate out: it starts following and remembers your jacket colours. Out on the ice, 0 on the remote finds you again by those colours, and it says what it's doing in your AirPods. Hold ◀ ▶ to turn the stand by hand. If ▶ turns it left, switch on Reverse motor.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { showSettings = false }
            }
        }
    }

    /// Hold to turn the stand by hand (aiming before you start).
    private func jogButton(_ speed: Int, icon: String) -> some View {
        Image(systemName: icon)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(.white)
            .background(Color.gray.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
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
                // The hips: what the stand actually aims at, steadier than any box edge.
                if let a = tracker.aim, tracker.state == .tracking {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                        .position(x: frame.minX + a.x * frame.width,
                                  y: frame.minY + a.y * frame.height)
                }
                if tracker.state == .idle, !tracker.enrolled, !camera.isRecording {
                    Text("Tap yourself once, here at the stand")
                        .font(.caption)
                        .padding(8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .position(x: frame.midX, y: frame.maxY - 40)
                }
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        guard frame.width > 0, frame.height > 0 else { return }
                        let p = CGPoint(x: (location.x - frame.minX) / frame.width,
                                        y: (location.y - frame.minY) / frame.height)
                        guard (0...1).contains(p.x), (0...1).contains(p.y) else { return }
                        controller.relax()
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

    /// Every processed frame: work out the motor speed, and save the box and joints if recording.
    private func handleTrack(_ update: PersonTracker.TrackUpdate) {
        controller.maxSpeed = turnSpeed
        var speed: Int
        switch update.intent {
        case .hold:
            controller.relax()
            speed = 0
        case let .follow(x, vx):
            speed = controller.speed(x: x, vx: vx)
        case .sweep(let direction):
            controller.relax()
            speed = direction * sweepSpeed
        }
        // Selfie camera: the picture is mirrored and the camera faces the other way, so the stand
        // has to turn the opposite way for the same box position.
        if frontCamera { speed = -speed }
        stand.setAuto(follow ? speed : 0)
        if let box = update.box, camera.isRecording, let t = camera.currentVideoTime() {
            trackLog.add(box, pose: update.pose, at: t)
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
    /// 100+ arms a 3 s wait: the next music button then runs after "3, 2, 1".
    /// Mark and follow buttons always happen straight away and don't use up the wait.
    private func handleRemote(_ command: RemoteCommand) {
        if command == .delayNext {
            cancelCountdown()
            delayArmed.toggle()
            delayArmedAt = Date()
            tracker.voice.sayNow(delayArmed ? "wait on" : "wait off")
            return
        }
        if command.isMusic {
            cancelCountdown()   // a new music button replaces a countdown that's still going
            if delayArmed && Date().timeIntervalSince(delayArmedAt) < 60 {
                delayArmed = false
                // pause first if this button is going to start music, so I can hear the count
                let pausing = command == .playPause && music.isPlaying
                startCountdown(pauseFirst: !pausing) { perform(command) }
                return
            }
            delayArmed = false
        }
        perform(command)
    }

    private func perform(_ command: RemoteCommand) {
        switch command {
        case .playPause: music.togglePlay()
        case .mark: if camera.isRecording { mark(from: .remote) }
        case .repeatSection: music.repeatSection()
        case .previousSection: if let song { music.previousSection(in: song) }
        case .nextSection: if let song { music.nextSection(in: song) }
        case .restartSong: music.restartSong()
        case .followMe:
            controller.relax()
            tracker.pickMe()
        case .stopFollowing:
            tracker.stopFollowing()
            controller.relax()
            stand.setAuto(0)
        case .delayNext:
            break
        case .section(let n):
            guard let song else { return }
            let sections = song.sections.sorted { $0.start < $1.start }
            guard n >= 1 && n <= sections.count else { return }
            music.playSection(sections[n - 1])
        }
    }

    /// "3, 2, 1" in the AirPods (and big on screen), then do it. Time to get into position.
    private func startCountdown(pauseFirst: Bool, then start: @escaping () -> Void) {
        cancelCountdown()
        if pauseFirst && music.isPlaying { music.pause() }
        countdownTask = Task { @MainActor in
            for n in [3, 2, 1] {
                countdownLeft = n
                tracker.voice.sayNow("\(n)")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            countdownLeft = nil
            countdownTask = nil
            start()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownLeft = nil
    }

    private func stop() {
        guard let base = draft else { return }
        saving = true
        Task {
            var s = base
            let duration = await camera.stopRecording()
            s.events = music.endLog()
            music.stopPlayback()
            s.duration = duration
            // The tracking log goes in its own file next to the video (it's big now that joints
            // are in it), and the session just points at it.
            let samples = trackLog.samples
            store.saveTrack(samples, for: &s)
            // Auto-marking: jumps, spins and falls from the joints. Off the main thread, so a long
            // session doesn't freeze the screen while it saves.
            // Skip anything within 2 s of a mark I made myself.
            let auto = await Task.detached { AutoMarker.find(in: samples) }.value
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
