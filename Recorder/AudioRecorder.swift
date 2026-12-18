@preconcurrency import AVFoundation

/// Capture the default input independently so that microphone-only use needs no screen permission.
final class AudioRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "eyelevel.microphone", qos: .userInitiated)
    private let sink: RecordingSink
    private let window: RecordingWindow
    private let tracks: [SoundSource: SoundWriter]
    private var observers: [NSObjectProtocol] = []
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()

    init(_ sources: [SoundSource], directory: URL, sink: RecordingSink, window: RecordingWindow) throws {
        self.sink = sink
        self.window = window
        tracks = try Dictionary(uniqueKeysWithValues: sources.map { ($0, try SoundWriter($0, directory: directory)) })
        super.init()
    }

    func start() throws {
        guard tracks[.microphone] != nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            let device = AVCaptureDevice.default(for: .audio)
        else { throw RecorderError.incomplete("Allow microphone access and connect the default input.") }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw RecorderError.incomplete("Cannot open microphone.") }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw RecorderError.incomplete("Cannot read microphone.") }
        session.addOutput(output)
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        observe(device)
        session.startRunning()
        guard session.isRunning else { throw RecorderError.incomplete("Microphone did not start.") }
    }

    private func observe(_ device: AVCaptureDevice) {
        let events: [(Notification.Name, AnyObject)] = [
            (AVCaptureDevice.wasDisconnectedNotification, device),
            (AVCaptureSession.runtimeErrorNotification, session),
            (AVCaptureSession.wasInterruptedNotification, session),
        ]
        observers = events.map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [sink] _ in
                sink.store { throw RecorderError.incomplete("Microphone capture failed or was interrupted.") }
            }
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func captureOutput(_: AVCaptureOutput, didOutput sample: CMSampleBuffer, from _: AVCaptureConnection) {
        receive(sample, clock: session.synchronizationClock, source: .microphone)
    }

    func receive(_ sample: CMSampleBuffer, clock: CMClock?, source: SoundSource) {
        guard let writer = tracks[source], window.contains(hostSeconds()) else { return }
        sink.submit { [window] in
            guard let clock else { throw RecorderError.incomplete("Missing audio clock.") }
            let time = CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
            let block = try SoundBlock(sample, hostTime: time)
            return { try writer.append(block, window: window) }
        }
    }

    func finish() throws -> [RecordingAudio] {
        if tracks[.microphone] != nil {
            let running = session.isRunning
            session.stopRunning()
            output.setSampleBufferDelegate(nil, queue: nil)
            queue.sync {}
            guard running else { throw RecorderError.incomplete("Microphone was interrupted.") }
        }
        sink.drain()
        if let error = sink.error { throw error }
        return try SoundSource.allCases.compactMap { try tracks[$0]?.close() }
    }
}
