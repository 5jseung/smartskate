import AVFoundation
import SwiftUI

/// Back camera -> one continuous video file. Every frame also goes to onFrame (tracking uses it).
/// The app is portrait. Camera frames stay in the sensor's sideways layout (cheaper than rotating 4K
/// frames); the video file is marked "rotate 90°" and Vision is told the picture is turned (.right).
final class CameraRecorder: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published private(set) var isRecording = false
    @Published var error: String?
    /// Goes up every time the camera is switched, so the preview can rebuild itself.
    @Published private(set) var configGeneration = 0

    /// Front camera = selfie mode, for testing while looking at the screen. Set before configure(),
    /// or call switchCamera(front:).
    var useFront = false

    /// Called for every camera frame, on a background queue.
    var onFrame: ((CMSampleBuffer) -> Void)?

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameQueue = DispatchQueue(label: "camera.frames")
    private let output = AVCaptureVideoDataOutput()
    private var configured = false

    // Only touched on frameQueue
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var started = false

    private let lock = NSLock()
    private var startTime: Double?

    func configure() async {
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        default: allowed = false
        }
        guard allowed else {
            await MainActor.run { self.error = "Camera access is off. Turn it on in Settings > SmartSkate." }
            return
        }
        sessionQueue.async { self.setUpSession() }
    }

    private func setUpSession() {
        if !configured {
            session.beginConfiguration()
            session.sessionPreset = session.canSetSessionPreset(.hd4K3840x2160) ? .hd4K3840x2160 : .high
            addCameraInput()
            output.alwaysDiscardsLateVideoFrames = false
            output.setSampleBufferDelegate(self, queue: frameQueue)
            if session.canAddOutput(output) { session.addOutput(output) }
            if let c = output.connection(with: .video), c.isVideoRotationAngleSupported(0) {
                c.videoRotationAngle = 0
            }
            session.commitConfiguration()
            configured = true
        }
        if !session.isRunning { session.startRunning() }
    }

    private func addCameraInput() {
        let position: AVCaptureDevice.Position = useFront ? .front : .back
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
    }

    /// Swap between the back camera and the front (selfie) camera. Not while recording.
    func switchCamera(front: Bool) {
        guard front != useFront, !isRecording else { return }
        useFront = front
        sessionQueue.async {
            guard self.configured else { return }
            self.session.beginConfiguration()
            for input in self.session.inputs { self.session.removeInput(input) }
            if !front, self.session.canSetSessionPreset(.hd4K3840x2160) {
                self.session.sessionPreset = .hd4K3840x2160
            } else {
                self.session.sessionPreset = .high      // the front camera can't do 4K on every phone
            }
            self.addCameraInput()
            if let c = self.output.connection(with: .video), c.isVideoRotationAngleSupported(0) {
                c.videoRotationAngle = 0
            }
            self.session.commitConfiguration()
            DispatchQueue.main.async { self.configGeneration += 1 }
        }
    }

    func shutdown() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    /// Seconds since the first recorded frame, or nil before recording starts.
    func currentVideoTime() -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let startTime else { return nil }
        let clock = session.synchronizationClock ?? CMClockGetHostTimeClock()
        return CMClockGetTime(clock).seconds - startTime
    }

    func startRecording(to url: URL) {
        frameQueue.async {
            do {
                let w = try AVAssetWriter(outputURL: url, fileType: .mov)
                let settings = self.output.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.expectsMediaDataInRealTime = true
                input.transform = CGAffineTransform(rotationAngle: .pi / 2)   // play back upright
                guard w.canAdd(input) else {
                    throw NSError(domain: "SmartSkate", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Couldn't set up the video file."])
                }
                w.add(input)
                self.writer = w
                self.writerInput = input
                self.started = false
                self.lock.lock(); self.startTime = nil; self.lock.unlock()
                DispatchQueue.main.async { self.isRecording = true }
            } catch {
                DispatchQueue.main.async { self.error = error.localizedDescription }
            }
        }
    }

    /// Finishes the file. Returns the video length in seconds.
    func stopRecording() async -> Double {
        let duration = currentVideoTime() ?? 0
        return await withCheckedContinuation { cont in
            frameQueue.async {
                guard let writer = self.writer, let input = self.writerInput else {
                    cont.resume(returning: 0); return
                }
                self.writer = nil
                self.writerInput = nil
                DispatchQueue.main.async { self.isRecording = false }
                guard self.started, writer.status == .writing else {
                    writer.cancelWriting()
                    cont.resume(returning: 0); return
                }
                input.markAsFinished()
                writer.finishWriting { cont.resume(returning: duration) }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let writer, let writerInput {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if !started, writer.startWriting() {
                writer.startSession(atSourceTime: pts)
                started = true
                lock.lock(); startTime = pts.seconds; lock.unlock()
            }
            if started, writer.status == .writing, writerInput.isReadyForMoreMediaData {
                writerInput.append(sampleBuffer)
            }
        }
        onFrame?(sampleBuffer)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        if let c = view.previewLayer.connection, c.isVideoRotationAngleSupported(90) {
            c.videoRotationAngle = 90   // portrait
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        if let c = view.previewLayer.connection, c.isVideoRotationAngleSupported(90) {
            c.videoRotationAngle = 90   // portrait
        }
    }
}
