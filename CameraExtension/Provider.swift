@preconcurrency import CoreMediaIO
import Foundation
import IOKit.audio
import os

private let log = Logger(subsystem: VirtualCamera.extensionBundleID, category: "extension")

private func hostTimeNanoseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

final class ProviderSource: NSObject, CMIOExtensionProviderSource {
    private let clientQueue: DispatchQueue?
    private(set) lazy var provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
    private let deviceSource = DeviceSource()

    init(clientQueue: DispatchQueue?) {
        self.clientQueue = clientQueue
        super.init()
        do {
            try provider.addDevice(deviceSource.device)
        } catch {
            fatalError("Cannot add the device: \(error.localizedDescription)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {
        log.info("Client connected: pid \(client.pid), signingID \(client.signingID ?? "nil", privacy: .public)")
    }
    func disconnect(from client: CMIOExtensionClient) {
        deviceSource.clientDisconnected(client.clientID)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionProviderProperties
    {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            result.manufacturer = VirtualCamera.name
        }
        return result
    }

    func setProviderProperties(_: CMIOExtensionProviderProperties) throws {}
}

/// One device with a sink stream from the host and a source stream for clients.
/// All mutable state is read and written on `queue`.
final class DeviceSource: NSObject, CMIOExtensionDeviceSource, @unchecked Sendable {
    // Each source needs self. Create all streams in init before the provider exposes the device.
    private let format: CMIOExtensionStreamFormat
    private(set) lazy var device = CMIOExtensionDevice(
        localizedName: VirtualCamera.name, deviceID: VirtualCamera.deviceID, legacyDeviceID: nil, source: self)
    private lazy var sourceStreamSource = StreamSource(direction: .source, format: format, device: self)
    private lazy var sinkStreamSource = StreamSource(direction: .sink, format: format, device: self)
    private lazy var sourceStream = CMIOExtensionStream(
        localizedName: "\(VirtualCamera.name) Video",
        streamID: VirtualCamera.sourceStreamID,
        direction: .source,
        clockType: .hostTime,
        source: sourceStreamSource
    )
    private lazy var sinkStream = CMIOExtensionStream(
        localizedName: "\(VirtualCamera.name) Sink",
        streamID: VirtualCamera.sinkStreamID,
        direction: .sink,
        clockType: .hostTime,
        source: sinkStreamSource
    )

    private let queue = DispatchQueue(label: "eyelevel.extension.device")
    private var producerID: UUID?
    /// The client whose buffers the consume loop reads.
    private var consumingID: UUID?
    /// Each start and stop of the sink makes a new generation. A read loop of an old generation stops.
    private var sinkGeneration = 0
    private var viewers = 0
    private var lastProducerFrame: UInt64 = 0
    /// The kind of the last frame that the source stream sent. A neutral frame has the time of its send, and a producer frame has the time of its capture, which is earlier. Thus a change of the kind is a discontinuity of time.
    private var lastSent = Sent.nothing
    private var publication = PublicationWindow()
    private enum Sent { case nothing, neutral, producer }
    private var neutralTimer: DispatchSourceTimer?
    private lazy var neutralBuffer: CVPixelBuffer? = Self.makeNeutralBuffer()
    /// From the buffer, so that it has the color of the buffer.
    private lazy var neutralFormat: CMVideoFormatDescription? = neutralBuffer.flatMap {
        try? CMVideoFormatDescription(imageBuffer: $0)
    }

    /// The host is absent when no producer frame arrived in this time.
    private static let producerTimeoutNanoseconds: UInt64 = 250_000_000

    private static func makeFormat() -> CMIOExtensionStreamFormat {
        var description: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: VirtualCamera.pixelFormat,
            width: Int32(VirtualCamera.width),
            height: Int32(VirtualCamera.height),
            extensions: nil,
            formatDescriptionOut: &description
        )
        guard status == noErr, let description else {
            fatalError("Cannot create the camera format: status \(status)")
        }
        return CMIOExtensionStreamFormat(
            formatDescription: description,
            maxFrameDuration: VirtualCamera.frameDuration,
            minFrameDuration: VirtualCamera.frameDuration,
            validFrameDurations: nil
        )
    }

    override init() {
        format = Self.makeFormat()
        super.init()
        do {
            try device.addStream(sourceStream)
            try device.addStream(sinkStream)
        } catch {
            fatalError("Cannot add the streams: \(error.localizedDescription)")
        }
    }

    // MARK: CMIOExtensionDeviceSource

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties
    {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            result.transportType = kIOAudioDeviceTransportTypeVirtual
        }
        if properties.contains(.deviceModel) {
            result.model = VirtualCamera.name
        }
        return result
    }

    func setDeviceProperties(_: CMIOExtensionDeviceProperties) throws {}

    // MARK: Stream events

    /// The sink accepts one producer.
    /// shortcut: the producer is not verified as the host. On macOS 27.2 `signingID` is "unknown" for each client, and the sandbox refuses a code signature lookup by pid (EPERM). Upgrade when a working identity check is found: docs/specs/virtual-camera.md.
    func authorize(_ client: CMIOExtensionClient, direction: CMIOExtensionStream.Direction) -> Bool {
        log.info(
            "Start request: direction \(direction.rawValue), pid \(client.pid), signingID \(client.signingID ?? "nil", privacy: .public)"
        )
        guard direction == .sink else { return true }
        return queue.sync {
            let owner = producerID ?? consumingID
            let accepted = owner == nil || owner == client.clientID
            if accepted {
                producerID = client.clientID
            } else {
                log.error("Rejected a second sink producer: pid \(client.pid)")
            }
            return accepted
        }
    }

    func start(direction: CMIOExtensionStream.Direction) {
        queue.async { [self] in
            switch direction {
            case .source:
                viewers += 1
                if viewers == 1 { startNeutralTimer() }
            case .sink:
                reconcileSink()
            @unknown default:
                break
            }
        }
    }

    func stop(direction: CMIOExtensionStream.Direction) {
        queue.async { [self] in
            switch direction {
            case .source:
                viewers = max(0, viewers - 1)
                if viewers == 0 {
                    neutralTimer?.cancel()
                    neutralTimer = nil
                }
            case .sink:
                reconcileSink()
            @unknown default:
                break
            }
        }
    }

    /// Sets the consume loop from the clients that stream now. The start and stop events of a producer that stops and starts quickly can arrive in a different order than its requests, so the event is not the state.
    private func reconcileSink() {
        let clients = sinkStream.streamingClients
        let owner = producerID ?? consumingID
        guard let client = clients.first(where: { owner == nil || $0.clientID == owner }) else {
            log.info("Sink: no producer streams, \(clients.count) clients")
            producerID = nil
            consumingID = nil
            sinkGeneration += 1
            return
        }
        producerID = client.clientID
        guard consumingID != client.clientID else { return }
        log.info("Sink: read from pid \(client.pid)")
        publication = PublicationWindow()
        consumingID = client.clientID
        sinkGeneration += 1
        consume(from: client, generation: sinkGeneration)
    }

    /// A producer that exits without a stop must not keep the sink.
    func clientDisconnected(_ clientID: UUID) {
        queue.async { [self] in
            guard producerID == clientID || consumingID == clientID else { return }
            producerID = nil
            consumingID = nil
            sinkGeneration += 1
        }
    }

    // MARK: Frames

    private func consume(from client: CMIOExtensionClient, generation: Int) {
        guard generation == sinkGeneration else { return }
        sinkStream.consumeSampleBuffer(from: client) { [self] buffer, sequenceNumber, _, _, error in
            nonisolated(unsafe) let buffer = buffer
            queue.async { [self] in
                guard generation == sinkGeneration else { return }
                guard let buffer else {
                    if let error { log.debug("Sink read: \(error.localizedDescription, privacy: .public)") }
                    // No buffer is ready. Ask again after a short time, so that an empty sink does not spin.
                    queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [self] in
                        consume(from: client, generation: generation)
                    }
                    return
                }
                let now = hostTimeNanoseconds()
                lastProducerFrame = now
                if viewers > 0 { send(buffer, neutral: false, at: now) }
                sinkStream.notifyScheduledOutputChanged(
                    CMIOExtensionScheduledOutput(sequenceNumber: sequenceNumber, hostTimeInNanoseconds: now))
                consume(from: client, generation: generation)
            }
        }
    }

    /// When the host sends no frames, clients get a neutral frame. The last face is not repeated.
    private func startNeutralTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: VirtualCamera.frameDuration.seconds)
        timer.setEventHandler { [self] in
            let now = hostTimeNanoseconds()
            guard now - lastProducerFrame > Self.producerTimeoutNanoseconds, let neutralBuffer, let neutralFormat
            else { return }
            let timing = CMSampleTimingInfo(
                duration: VirtualCamera.frameDuration,
                presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                decodeTimeStamp: .invalid
            )
            guard
                let sample = try? CMSampleBuffer(
                    imageBuffer: neutralBuffer, formatDescription: neutralFormat, sampleTiming: timing)
            else { return }
            send(sample, neutral: true, at: now)
        }
        timer.resume()
        neutralTimer = timer
    }

    private func send(_ sample: CMSampleBuffer, neutral: Bool, at now: UInt64) {
        let kind = neutral ? Sent.neutral : .producer
        let changed = lastSent != .nothing && lastSent != kind
        lastSent = kind
        let sent = neutral ? now : hostTimeNanoseconds()
        if !neutral { PublicationTime.stamp(sample, nanoseconds: sent) }
        sourceStream.send(sample, discontinuity: changed ? [.time] : [], hostTimeInNanoseconds: sent)
        if !neutral, let summary = publication.add(sample.presentationTimeStamp, now: sent) {
            log.info("\(summary, privacy: .public)")
        }
    }

    private static func makeNeutralBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            VirtualCamera.width,
            VirtualCamera.height,
            VirtualCamera.pixelFormat,
            VirtualCamera.pixelBufferAttributes as CFDictionary,
            &buffer
        )
        guard let buffer else { return nil }
        // The color of the source profile: Rec. 709. A client must not guess it for this frame.
        for (key, value) in [
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
        ] { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        // Video range black: luma 16, chroma 128.
        for (plane, value) in [(0, Int32(16)), (1, Int32(128))] {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return nil }
            memset(
                base, value,
                CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
        }
        return buffer
    }
}

final class StreamSource: NSObject, CMIOExtensionStreamSource {
    let formats: [CMIOExtensionStreamFormat]
    private let direction: CMIOExtensionStream.Direction
    private unowned let device: DeviceSource

    init(direction: CMIOExtensionStream.Direction, format: CMIOExtensionStreamFormat, device: DeviceSource) {
        self.direction = direction
        formats = [format]
        self.device = device
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        let common: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        return direction == .sink
            ? common.union([.streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]) : common
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties
    {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            result.activeFormatIndex = 0
        }
        if properties.contains(.streamFrameDuration) {
            result.frameDuration = VirtualCamera.frameDuration
        }
        // One pending frame: a full sink makes the host drop the frame, not queue it.
        if properties.contains(.streamSinkBufferQueueSize) {
            result.sinkBufferQueueSize = 1
        }
        if properties.contains(.streamSinkBuffersRequiredForStartup) {
            result.sinkBuffersRequiredForStartup = 1
        }
        return result
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        // The stream has one format. Other requests are rejected explicitly.
        let otherFormat = streamProperties.activeFormatIndex.map { $0 != 0 } ?? false
        let otherDuration = streamProperties.frameDuration.map { $0 != VirtualCamera.frameDuration } ?? false
        if otherFormat || otherDuration {
            throw NSError(
                domain: NSOSStatusErrorDomain, code: Int(kCMIOHardwareIllegalOperationError),
                userInfo: [NSLocalizedDescriptionKey: "The stream has one format and one frame duration"])
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        device.authorize(client, direction: direction)
    }

    func startStream() throws {
        device.start(direction: direction)
    }

    func stopStream() throws {
        device.stop(direction: direction)
    }
}
