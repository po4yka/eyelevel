@preconcurrency import AVFoundation

/// The session must accept each item after the previous item has been added.
extension AVCaptureSession {
    func attach(_ input: AVCaptureInput, output: AVCaptureOutput) throws {
        guard canAddInput(input) else { throw CaptureError.session("The session rejected the camera input.") }
        addInput(input)
        do {
            try attachOutput(output)
        } catch {
            removeInput(input)
            throw error
        }
    }

    func attachOutput(_ output: AVCaptureOutput) throws {
        guard !outputs.contains(where: { $0 === output }), canAddOutput(output) else {
            throw CaptureError.session("The session rejected the video output.")
        }
        addOutput(output)
    }
}

/// A client of the virtual camera. Stop waits for the last callback before the caller reads its counters.
final class CameraClient {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue: DispatchQueue

    init(device: AVCaptureDevice, delegate: AVCaptureVideoDataOutputSampleBufferDelegate, label: String) throws {
        queue = DispatchQueue(label: label)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: VirtualCamera.pixelFormat]
        try session.attach(AVCaptureDeviceInput(device: device), output: output)
        output.setSampleBufferDelegate(delegate, queue: queue)
        session.startRunning()
        guard session.isRunning else {
            stop()
            throw CaptureError.session("The virtual camera session did not start.")
        }
    }

    func stop() {
        session.stopRunning()
        Self.drain(output, queue: queue)
    }

    static func drain(_ output: AVCaptureVideoDataOutput, queue: DispatchQueue) {
        output.setSampleBufferDelegate(nil, queue: nil)
        queue.sync {}
    }
}

enum CameraReadiness {
    static func wait(until limit: Double, problem: () -> String?) throws {
        while let reason = problem() {
            guard hostSeconds() < limit else { throw CaptureError.session(reason) }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    static func problem(connected: Bool, suspended: Bool, busy: Bool) -> String? {
        if !connected { return "The camera is disconnected." }
        if suspended { return "The camera is suspended." }
        if busy { return "Another application uses the camera." }
        return nil
    }
}
