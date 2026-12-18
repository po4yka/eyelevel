import CoreImage
import Foundation
import Vision

extension LiveEyeCheck {
    init(_ frame: PreviewFrame) {
        if frame.faces == 0 {
            self = .missing
            return
        }
        guard frame.faces == 1 else {
            self = .multiple
            return
        }
        guard let left = frame.left, let right = frame.right else {
            self = .eyes
            return
        }
        self.init(left.quality, right.quality, uneven: frame.uneven)
    }

    private init(_ left: EyeReliability, _ right: EyeReliability, uneven: Bool) {
        let faults = left.faults + right.faults
        if faults.contains(.dark) {
            self = .dark
        } else if faults.contains(.bright) {
            self = .bright
        } else if !faults.isEmpty {
            self = .contrast
        } else if uneven {
            self = .uneven
        } else if left.warnings.contains(.blur) || right.warnings.contains(.blur) {
            self = .blur
        } else {
            self = .clear
        }
    }

    static func inspect(_ request: QualityChannel.Request, in folder: URL, context: CIContext) async throws -> Self {
        let image = try load(request, in: folder, context: context)
        switch PlayerReliability.sceneIssue(image) {
        case .darkScene: return .dark
        case .brightScene: return .bright
        default: break
        }
        let faces = try await DetectFaceLandmarksRequest(.revision3).perform(on: image)
        var analysis = PreviewAnalysis()
        let sample = PreviewFrame(
            image: image, faces: faces.count, cadence: PreviewCadence(),
            effects: [:], time: request.frame.hostSeconds)
        return Self(analysis.inspect(sample, faces: faces))
    }

    private static func load(_ request: QualityChannel.Request, in folder: URL, context: CIContext) throws -> CGImage {
        let frame = request.frame
        let names = [request.session, request.stream]
        guard names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0") }),
            frame.planes.count == 2, let size = frame.planes.first,
            (1...8192).contains(size.width), (1...8192).contains(size.height)
        else { throw LocalFailure("Invalid quality sample.") }
        let bytes = try PlaneRows.sampleBytes(frame.pixelFormat)
        for (index, plane) in frame.planes.enumerated() {
            let width = index == 0 ? size.width : (size.width + 1) / 2
            let height = index == 0 ? size.height : (size.height + 1) / 2
            guard plane.width == width, plane.height == height, plane.bytesPerRow == width * bytes * (index + 1),
                plane.rawLength == plane.bytesPerRow * height, (1...plane.rawLength).contains(plane.storedLength)
            else { throw LocalFailure("Invalid quality plane.") }
        }
        guard folder.resolvingSymlinksInPath().path == folder.path else {
            throw LocalFailure("The recording folder changed.")
        }
        let root = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw LocalFailure("Cannot open the recording folder.") }
        defer { close(root) }
        let path = (names + [FrameStreamWriter.framesFile]).joined(separator: "/")
        let descriptor = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw LocalFailure("Cannot read the quality sample.") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        let source = try RecordedVideo.image(frame, from: file)
        guard let image = context.createCGImage(source, from: source.extent) else {
            throw LocalFailure("Cannot render a quality sample.")
        }
        return image
    }
}

extension QualityChannel {
    static func attach(to process: Process, split: String, budget: Int) throws -> Self? {
        var environment = ProcessInfo.processInfo.environment
        environment[AppText.childKey] = AppText.code(AppText.language)
        environment["EYELEVEL_REST_SECONDS"] = String(budget)
        environment[key] = nil
        let pair = split == "test" ? nil : try pair()
        if let pair {
            process.standardInput = pair.recorder.handle
            environment[key] = "1"
        }
        process.environment = environment
        return pair?.host
    }

    func serve(folder: URL) async {
        let context = CIContext()
        while !Task.isCancelled {
            guard let request = read(Request.self) else {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                continue
            }
            let age = hostSeconds() - request.frame.hostSeconds
            let result: LiveEyeCheck
            if (0..<1).contains(age) {
                do { result = try await LiveEyeCheck.inspect(request, in: folder, context: context) } catch {
                    result = .unavailable
                }
            } else {
                result = .unavailable
            }
            guard !Task.isCancelled else { return }
            _ = write(Reply(index: request.frame.index, check: result))
        }
    }
}
