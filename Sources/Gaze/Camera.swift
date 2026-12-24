import AVFoundation

/// The built-in FaceTime camera, shared by setup and the lock screen (never both at once).
/// Only the built-in camera is used: virtual cameras and iPhone Continuity Camera are refused,
/// so injected video can't be fed in.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = Camera()

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "gaze.camera", qos: .userInteractive)
    private let control = DispatchQueue(label: "gaze.camera.control")
    // `queue.sync` from the main thread can wait forever here: while frames keep arriving the
    // camera queue never lets the main thread in. Two locks instead: `state` guards `handler` and
    // is held only for a moment; `frame` is held while a frame is handled, so `stop()` can wait
    // for the one frame in progress and no longer.
    private let state = NSLock()
    private let frame = NSLock()
    private var handler: ((CVPixelBuffer) -> Void)?   // guarded by `state`
    private var input: AVCaptureDeviceInput?

    enum Failure: Error, CustomStringConvertible {
        case denied, noCamera, setup
        var description: String {
            switch self {
            case .denied: "Camera access is off for Gaze"
            case .noCamera: "No built-in camera found"
            case .setup: "The camera couldn't be set up"
            }
        }
    }

    static var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    static func requestAccess(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in DispatchQueue.main.async { done(granted) } }
    }

    /// (Re)builds the camera input. Called before every start, because the input can go stale after sleep.
    private func configure() throws {
        guard Self.isAuthorized else { throw Failure.denied }
        guard let device = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera],
                                                            mediaType: .video, position: .unspecified).devices.first
        else { throw Failure.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let input { session.removeInput(input) }
        let newInput = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(newInput) else { throw Failure.setup }
        session.addInput(newInput)
        input = newInput
        if session.outputs.isEmpty {
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw Failure.setup }
            session.addOutput(output)
        }
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
    }

    /// Streams frames to `handler` on the camera queue until `stop()`. Starting blocks for up to
    /// about a second on Intel FaceTime cameras, so it runs off the main thread.
    func start(_ handler: @escaping (CVPixelBuffer) -> Void, failed: @escaping (Error) -> Void = { _ in }) {
        state.lock(); self.handler = handler; state.unlock()
        control.async { [self] in
            do {
                if session.isRunning { return }
                try configure()
                session.startRunning()
            } catch {
                Log.info("camera start failed: \(error)")
                DispatchQueue.main.async { failed(error) }
            }
        }
    }

    /// Stops frames. When it returns, the handler isn't running and won't run again.
    func stop() {
        state.lock(); handler = nil; state.unlock()
        frame.lock(); frame.unlock()   // waits for the frame in progress, if any
        control.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        frame.lock(); defer { frame.unlock() }
        state.lock(); let handler = self.handler; state.unlock()
        guard let handler, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        handler(pixels)
    }
}
