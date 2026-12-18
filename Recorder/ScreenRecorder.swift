import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

/// Owned by the short-lived recording process. Only the output queue accepts display frames.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "eyelevel.display", qos: .userInitiated)
    private let sink: RecordingSink
    private let camera: RecordingSink
    private let recordsDisplay: Bool
    private let audio: AudioRecorder?
    private let window: RecordingWindow
    private let display = CGMainDisplayID()
    private let mode: CGDisplayMode
    private let ready = DispatchSemaphore(value: 0)
    private var stream: SCStream?
    private var previous: CMTime?
    private var closed = false

    init(directory: URL, camera: RecordingSink, window: RecordingWindow, recordsDisplay: Bool, audio: AudioRecorder?)
        throws
    {
        guard let mode = CGDisplayCopyDisplayMode(display) else { throw RecorderError.file("No main display.") }
        self.mode = mode
        self.camera = camera
        self.window = window
        self.recordsDisplay = recordsDisplay
        self.audio = audio
        sink =
            recordsDisplay
            ? try RecordingSink(
                directory: directory.appendingPathComponent(ScreenTrack.folder),
                window: window, sessionID: camera.writer.sessionID) : camera
        super.init()
    }

    var failure: String? {
        guard CGMainDisplayID() == display, CGDisplayCopyDisplayMode(display)?.ioDisplayModeID == mode.ioDisplayModeID
        else { return "The recorded display changed." }
        return sink.error?.localizedDescription
    }

    private func beginCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.displays.first(where: { $0.displayID == display }) else {
            throw RecorderError.file("Cannot capture the main display.")
        }
        let config = SCStreamConfiguration()
        let size = ScreenTrack.size(mode.pixelWidth, mode.pixelHeight)
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.width = size.width
        config.height = size.height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 4
        config.capturesAudio = audio != nil
        config.sampleRate = 48000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = false
        let filter = SCContentFilter(display: target, excludingWindows: [])
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        if recordsDisplay { try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) }
        if audio != nil { try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        guard !queue.sync(execute: { closed }) else { return }
        try await capture.startCapture()
        // A startup timeout can close the receiver before the start callback returns.
        let late = queue.sync {
            if !closed { stream = capture }
            return closed
        }
        if late { try await capture.stopCapture() }
    }

    func start() throws {
        let started = DispatchSemaphore(value: 0)
        Task.detached { [self] in
            defer { started.signal() }
            do {
                try await beginCapture()
            } catch { sink.store { throw error } }
        }
        guard started.wait(timeout: .now() + 10) == .success else {
            throw RecorderError.incomplete("Screen capture startup timed out.")
        }
        if let error = sink.error { throw error }
        guard recordsDisplay else { return }
        guard ready.wait(timeout: .now() + 4) == .success else {
            throw RecorderError.incomplete("No initial display frame.")
        }
        if let error = sink.error { throw error }
    }

    func stream(_: SCStream, didStopWithError error: Error) {
        sink.store { throw error }
        ready.signal()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !closed, sink.error == nil else { return }
        if type == .audio {
            audio?.receive(sample, clock: stream.synchronizationClock, source: .system)
            return
        }
        guard type == .screen, recordsDisplay else { return }
        let arrival = hostSeconds()
        guard window.contains(arrival) else { return }
        sink.store {
            guard
                let items = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]], let info = items.first
            else { throw RecorderError.incomplete("Missing screen frame information.") }
            guard
                let time = try Self.displayTime(
                    info, hasImage: sample.imageBuffer != nil, arrival: arrival, previous: previous),
                let image = sample.imageBuffer
            else { return }
            sink.enqueue(image, time: time, arrival: arrival, effects: [:])
            if previous == nil {
                camera.pairWithDisplay(at: time)
                ready.signal()
            }
            previous = time
        }
        if sink.error != nil { ready.signal() }
    }

    static func displayTime(_ info: [SCStreamFrameInfo: Any], hasImage: Bool, arrival: Double, previous: CMTime?) throws
        -> CMTime?
    {
        guard let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { throw RecorderError.incomplete("Missing screen frame status.") }
        if status == .idle || (status == .started && !hasImage) { return nil }
        guard status == .complete || status == .started, hasImage,
            let ticks = info[.displayTime] as? UInt64, ticks > 0
        else { throw RecorderError.incomplete("Display capture interrupted.") }
        let time = CMClockMakeHostTimeFromSystemUnits(ticks)
        guard time.isNumeric, time.seconds <= arrival, previous.map({ time > $0 }) ?? true else {
            throw RecorderError.incomplete("Invalid display clock.")
        }
        return time
    }

    /// First stop callbacks for both output types, including late callbacks after a startup timeout.
    private func stopOutput(requireStream: Bool) throws {
        let active = queue.sync {
            closed = true
            defer { stream = nil }
            return stream
        }
        defer { if recordsDisplay { sink.drain() } }
        guard let active else {
            if requireStream { throw RecorderError.incomplete("No screen stream.") }
            return
        }
        let done = DispatchSemaphore(value: 0)
        active.stopCapture { [sink] error in
            if let error { sink.store { throw error } }
            done.signal()
        }
        guard done.wait(timeout: .now() + 5) == .success else {
            throw RecorderError.incomplete("Screen capture stop timed out.")
        }
    }

    func abort() {
        do { try stopOutput(requireStream: false) } catch { sink.store { throw error } }
        if recordsDisplay { sink.abort() }
    }

    func finish() throws -> ScreenTrack? {
        try stopOutput(requireStream: true)
        if let failure { throw RecorderError.incomplete(failure) }
        guard recordsDisplay else { return nil }
        let end = try sink.finish(status: .running, failure: failure, targetsSHA256: StreamEnd.noTargets)
        return ScreenTrack(pixels: [mode.pixelWidth, mode.pixelHeight], indexSHA256: end.indexSHA256)
    }
}
