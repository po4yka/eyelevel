import CoreImage
import CoreMedia
import Vision

enum PlayerMode: String, CaseIterable {
    case source = "Source"
    case vision = "Vision"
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
    let output: CGImage?
    let eyes: [[CGPoint]]
    let blink: BlinkReading?
    let alignment: AlignmentReport?
    let unavailable: String?
    let decodeMS: Double
    let processMS: Double
}

actor PlayerEngine {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var recording: RecordedVideo?
    private var movie: MovieVideo?
    private var renderer: PlayerRenderer?
    private var blinks = BlinkDetector(input: .vision)
    private var normalization = PlayerNormalization()
    private var previous: Int?

    func open(_ url: URL) async throws -> PlayerTimeline {
        blinks = BlinkDetector(input: .vision)
        normalization.reset()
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
        var output: CGImage?
        var eyes = [[CGPoint]]()
        var alignment: AlignmentReport?
        var unavailable: String?
        if !mode.normalizes { normalization.reset() }
        var blink: BlinkReading?
        if mode != .blinks { blinks = BlinkDetector(input: .vision) }
        if mode == .vision || mode.normalizes || mode == .blinks {
            eyes = try await Self.landmarks(source)
            try Task.checkCancellation()
            if mode == .blinks {
                blink = blinks.update(
                    LidPair.measure(eyes), index: index, time: timeline.elapsed(index),
                    reset: timeline.blinkGaps.contains(index))
            } else if mode.normalizes {
                do {
                    (output, alignment) = try normalization.process(
                        source, contours: eyes,
                        request: .init(
                            region: mode == .eyes ? .eyes : .face, options: settings, index: index, timeline: timeline))
                } catch let failure as GeometryFailure {
                    normalization.reset()
                    unavailable = failure.localizedDescription
                }
            }
        } else if mode != .source {
            output = try process(image, index: index, timeline: timeline, mode: mode, proxies: proxies)
        }
        if alignment != nil || output == nil { previous = nil }
        return PlayerFrame(
            index: index, source: source, output: output, eyes: eyes, blink: blink, alignment: alignment,
            unavailable: unavailable,
            decodeMS: (decoded - start) * 1000, processMS: (hostSeconds() - decoded) * 1000)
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

    private static func landmarks(_ image: CGImage) async throws -> [[CGPoint]] {
        let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
        guard faces.count == 1, let marks = faces.first?.landmarks else { return [] }
        let size = CGSize(width: image.width, height: image.height)
        return [marks.leftEye, marks.rightEye].compactMap { $0?.pointsInImageCoordinates(size, origin: .upperLeft) }
    }
}
