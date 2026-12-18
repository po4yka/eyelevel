import CoreImage
import CoreMedia

enum PlayerMode: String, CaseIterable {
    case source = "Source"
    case vision = "Vision"
    case geometryQuality = "Tracking quality"
    case reliability = "Frame reliability"
    case detectors = "Compare detectors"
    case tracking = "Eye tracking"
    case irises = "Iris detector"
    case blinks = "Blink detector"
    case eyes = "Normalize eyes"
    case face = "Normalize face"

    case metal = "Metal"
    case compare = "Compare"
    case proxy = "Core ML proxy"

    var normalizes: Bool { self == .eyes || self == .face }
}

struct PlayerFrame: Sendable {
    let index: Int
    let source: CGImage
    let decodeMS: Double
    var display: CGImage?
    var processMS = 0.0
    var entry: StoredFrame?
    var output: CGImage?
    var eyes = [[CGPoint]]()
    var irises: IrisFrame?
    var blink: BlinkReading?
    var alignment: AlignmentReport?
    var unavailable: String?
    var reliability: ReliabilityReport?
    var comparison: DetectorSample?
    var tracking: TrackingReport?
}

actor PlayerEngine {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var screenCache: (index: Int, image: CGImage)?
    private var recording: RecordedVideo?
    private var movie: MovieVideo?
    private var renderer: PlayerRenderer?
    private var reliability: PlayerReliability?
    private let tracker = PlayerTracking()
    private var iris = PlayerIris()
    private var blinks = BlinkDetector(input: .vision)
    private var normalization = PlayerNormalization()
    private var comparing = false
    private var previous: Int?

    func open(_ url: URL) async throws -> PlayerTimeline {
        await reliability?.close()
        reliability = nil
        await tracker.reset()
        iris = PlayerIris()
        blinks = BlinkDetector(input: .vision)
        normalization.reset()
        screenCache = nil
        recording = nil
        movie = nil
        renderer = nil
        previous = nil
        guard url.isFileURL else { throw LocalFailure("Select a local video.") }
        if url.hasDirectoryPath {
            let directory = try RecordingLimits.directory(url.path)
            for name in [FrameStreamWriter.indexFile, FrameStreamWriter.framesFile] {
                try PlayerFiles.regular(directory.appendingPathComponent(name))
            }
            let video = try RecordedVideo(directory: directory)
            recording = video
            return video.timeline
        }
        try PlayerFiles.regular(url)
        let video = try await MovieVideo(url: url.resolvingSymlinksInPath())
        movie = video
        return video.timeline
    }

    func exportFrame(_ index: Int, timelineID: UUID) async throws -> PlayerFrame {
        guard (movie?.timeline ?? recording?.timeline)?.id == timelineID else {
            throw LocalFailure("The video changed. Open the export again.")
        }
        return try await frame(index, mode: .source)
    }

    func frame(_ index: Int, mode: PlayerMode, proxies: URL? = nil, settings: NormalizationOptions = .init())
        async throws -> PlayerFrame
    {
        let start = hostSeconds()
        guard let timeline = movie?.timeline ?? recording?.timeline, timeline.times.indices.contains(index)
        else { throw LocalFailure("Frame outside the video.") }
        let image = try await decode(index)
        try Task.checkCancellation()
        let source = try render(image)
        let decoded = hostSeconds()
        await resetInactive(mode)
        var frame = PlayerFrame(index: index, source: source, decodeMS: (decoded - start) * 1000)
        frame.entry = recording?.entry(index)
        if mode == .source { frame.display = try screenImage(index) }
        if mode == .detectors {
            frame.comparison = try await compare(source, index: index, timeline: timeline)
        } else if mode == .reliability || mode == .geometryQuality {
            frame = try await inspector(mode).inspect(frame, timeline: timeline)
        } else if mode == .tracking {
            let result = try await tracker.process(source, index: index, timeline: timeline)
            frame.output = result.image
            frame.alignment = result.alignment
            frame.tracking = result.report
        } else if mode == .vision || mode.normalizes || mode == .blinks || mode == .irises {
            let landmarks = try await DetectorLandmarks.detect(source)
            frame.eyes = landmarks.eyes
            try Task.checkCancellation()
            (frame.irises, frame.blink) = detect(
                mode, source: source, eyes: frame.eyes, index: index, timeline: timeline)
            frame.irises?.head = landmarks.head
            if mode.normalizes {
                try normalize(&frame, mode: mode, settings: settings, timeline: timeline)
            }
        } else if mode != .source {
            frame.output = try process(image, index: index, timeline: timeline, mode: mode, proxies: proxies)
        }
        if frame.alignment != nil || frame.output == nil { previous = nil }
        frame.processMS = (hostSeconds() - decoded) * 1000
        return frame
    }

    private func screenImage(_ index: Int) throws -> CGImage? {
        guard let recording, let display = recording.screenEntry(index) else { return nil }
        if screenCache?.index != display.index {
            screenCache = (display.index, try render(recording.screenImage(display)))
        }
        return screenCache?.image
    }

    private func normalize(
        _ frame: inout PlayerFrame, mode: PlayerMode, settings: NormalizationOptions, timeline: PlayerTimeline
    ) throws {
        let region: NormalizedRegion = mode == .eyes ? .eyes : .face
        let request = PlayerNormalization.Request(
            region: region, options: settings, index: frame.index, timeline: timeline)
        do {
            (frame.output, frame.alignment) = try normalization.process(
                frame.source, contours: frame.eyes, request: request)
        } catch let failure as GeometryFailure {
            normalization.reset()
            frame.unavailable = failure.localizedDescription
        }
    }

    private func inspector(_ mode: PlayerMode) -> PlayerReliability {
        let check = mode == .reliability
        if let reliability, reliability.compare == check { return reliability }
        let value = PlayerReliability(compare: check)
        reliability = value
        return value
    }

    private func detect(_ mode: PlayerMode, source: CGImage, eyes: [[CGPoint]], index: Int, timeline: PlayerTimeline)
        -> (IrisFrame?, BlinkReading?)
    {
        if mode == .irises {
            return (iris.process(source, eyes: eyes, index: index, timeline: timeline), nil)
        }
        if mode == .blinks {
            let reading = blinks.update(
                LidPair.measure(eyes), index: index, time: timeline.elapsed(index),
                reset: timeline.gaps.contains(index))
            return (nil, reading)
        }
        return (nil, nil)
    }

    private func resetInactive(_ mode: PlayerMode) async {
        if mode != .reliability && mode != .geometryQuality
            || reliability.map({ $0.compare != (mode == .reliability) }) == true
        {
            await reliability?.close()
            reliability = nil
        }
        if comparing != (mode == .detectors) {
            await resetComparison()
            comparing = mode == .detectors
        } else if !comparing && mode != .tracking {
            await tracker.reset()
        }
        if !mode.normalizes { normalization.reset() }
        if mode != .irises && mode != .detectors { iris = PlayerIris() }
        if mode != .blinks { blinks = BlinkDetector(input: .vision) }
    }

    private func decode(_ index: Int) async throws -> CIImage {
        if let movie { return try await movie.image(index) }
        if let recording { return try recording.image(index) }
        throw LocalFailure("No video.")
    }

    private func process(_ image: CIImage, index: Int, timeline: PlayerTimeline, mode: PlayerMode, proxies: URL?) throws
        -> CGImage
    {
        if mode == .proxy && proxies == nil { throw LocalFailure("Select compiled proxy models.") }
        let directory = mode == .proxy ? proxies : nil
        if renderer?.directory != directory || renderer == nil {
            renderer = try PlayerRenderer(directory: directory)
        }
        guard let renderer else { throw LocalFailure("Cannot start Metal.") }
        if previous != index - 1 || timeline.gaps.contains(index) { renderer.pipeline.advanceEpoch() }
        let result = try render(renderer.process(image, at: timeline.times[index], context: context))
        previous = index
        return result
    }

    private func render(_ image: CIImage) throws -> CGImage {
        guard
            let result = context.createCGImage(
                image, from: image.extent, format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else { throw LocalFailure("Cannot render frame.") }
        return result
    }

    func resetComparison() async {
        await tracker.reset()
        iris = PlayerIris()
    }

    private func compare(_ image: CGImage, index: Int, timeline: PlayerTimeline) async throws -> DetectorSample {
        let start = hostSeconds()
        let marks = try await DetectorLandmarks.detect(image)
        try Task.checkCancellation()
        let vision = hostSeconds()
        let fit = iris.process(image, eyes: marks.eyes, index: index, timeline: timeline)
        let fitted = hostSeconds()
        let result = try await tracker.process(image, index: index, timeline: timeline)
        let end = hostSeconds()
        var sample = marks.sample(index: index, iris: fit, report: result.report)
        sample.visionMS = (vision - start) * 1000
        sample.irisMS = (fitted - vision) * 1000
        sample.trackMS = (end - fitted) * 1000
        return sample
    }
}
