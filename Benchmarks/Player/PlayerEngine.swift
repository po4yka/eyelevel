import CoreImage
import CoreMedia
import Vision

enum PlayerMode: String, CaseIterable {
    case source = "Source"
    case vision = "Vision"
    case metal = "Metal"
    case compare = "Compare"
    case proxy = "Core ML proxy"
}

struct PlayerFrame: Sendable {
    let index: Int
    let source: CGImage
    let output: CGImage?
    let eyes: [[CGPoint]]
    let decodeMS: Double
    let processMS: Double
}

actor PlayerEngine {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var recording: RecordedVideo?
    private var movie: MovieVideo?
    private var renderer: PlayerRenderer?
    private var previous: Int?

    func open(_ url: URL) async throws -> PlayerTimeline {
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

    func frame(_ index: Int, mode: PlayerMode, proxies: URL? = nil) async throws -> PlayerFrame {
        let start = hostSeconds()
        guard let timeline = movie?.timeline ?? recording?.timeline, timeline.times.indices.contains(index)
        else { throw LocalFailure("Frame outside the video.") }
        let image: CIImage
        if let movie {
            image = try await movie.image(index)
        } else if let recording {
            image = try recording.image(index)
        } else {
            throw LocalFailure("No video.")
        }
        try Task.checkCancellation()
        let source = try render(image)
        let decoded = hostSeconds()
        var output: CGImage?
        var eyes = [[CGPoint]]()
        if mode == .vision {
            eyes = try await Self.landmarks(source)
        } else if mode != .source {
            if mode == .proxy && proxies == nil { throw LocalFailure("Select compiled proxy models.") }
            let directory = mode == .proxy ? proxies : nil
            if renderer?.directory != directory || renderer == nil {
                renderer = try PlayerRenderer(directory: directory)
            }
            guard let renderer else { throw LocalFailure("Cannot start Metal.") }
            if previous != index - 1 || timeline.gaps.contains(index) { renderer.pipeline.advanceEpoch() }
            output = try render(renderer.process(image, at: timeline.times[index], context: context))
        }
        previous = output == nil ? nil : index
        return PlayerFrame(
            index: index, source: source, output: output, eyes: eyes,
            decodeMS: (decoded - start) * 1000, processMS: (hostSeconds() - decoded) * 1000)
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
