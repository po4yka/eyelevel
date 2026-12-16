@preconcurrency import AVFoundation

/// The capture resolution is independent of the only published profile.
enum CaptureSize: String, CaseIterable {
    case hd = "1280x720"
    case fullHD = "1920x1080"

    var width: Int { self == .hd ? VirtualCamera.width : 1920 }
    var height: Int { self == .hd ? VirtualCamera.height : 1080 }
    var box: RenderBox {
        RenderBox(
            x: (width - FrameRenderer.cropWidth) / 2, y: (height - FrameRenderer.cropHeight) / 2,
            width: FrameRenderer.cropWidth, height: FrameRenderer.cropHeight)
    }

    func accepts(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetWidth(buffer) == width && CVPixelBufferGetHeight(buffer) == height
            && CVPixelBufferGetPixelFormatType(buffer) == VirtualCamera.pixelFormat
    }
}

struct CaptureMode {
    let size: CaptureSize
    let index: Int?

    init(size: CaptureSize = .hd, index: Int? = nil) {
        self.size = size
        self.index = index
    }

    func select(from formats: [CaptureSize?]) throws -> Int {
        guard let selected = index ?? formats.firstIndex(of: size),
            formats.indices.contains(selected), formats[selected] == size
        else { throw CaptureError.session("No matching camera format for \(size.rawValue) at the source frame rate.") }
        return selected
    }

    static func available(_ format: AVCaptureDevice.Format) -> CaptureSize? {
        let dimensions = format.formatDescription.dimensions
        guard supportsRate(format) else { return nil }
        return CaptureSize.allCases.first { $0.width == dimensions.width && $0.height == dimensions.height }
    }

    static func supportsRate(_ format: AVCaptureDevice.Format) -> Bool {
        let duration = VirtualCamera.frameDuration
        return format.videoSupportedFrameRateRanges.contains {
            $0.minFrameDuration <= duration && duration <= $0.maxFrameDuration
        }
    }

    static func list() -> Never {
        guard CameraCapture.waitForAccess() else {
            print("FAIL: no camera permission")
            exit(1)
        }
        for camera in CaptureRequest.surveyDevices() {
            guard let device = AVCaptureDevice(uniqueID: camera.id) else { continue }
            print("\(camera.name) --camera \"\(camera.id)\"")
            for (index, format) in device.formats.enumerated() {
                guard let size = available(format) else { continue }
                print(
                    "  --format \(size.rawValue):\(index) device subtype \(format.formatDescription.mediaSubType.rawValue)"
                )
            }
        }
        exit(0)
    }
}

struct CaptureRequest {
    let cameraID: String?
    let mode: CaptureMode

    init(arguments: [String]) throws {
        func value(_ key: String) throws -> String? {
            if arguments.contains(where: { $0.hasPrefix(key + "=") }) {
                throw CaptureError.session("Use a space after \(key).")
            }
            guard let i = arguments.firstIndex(of: key) else { return nil }
            guard arguments.lastIndex(of: key) == i, i + 1 < arguments.count,
                !arguments[i + 1].isEmpty, !arguments[i + 1].hasPrefix("--")
            else { throw CaptureError.session("Supply one value for \(key).") }
            return arguments[i + 1]
        }
        cameraID = try value("--camera")
        let raw = try value("--format") ?? CaptureSize.hd.rawValue
        let parts = raw.components(separatedBy: ":")
        guard let size = CaptureSize(rawValue: parts[0]), parts.count <= 2 else {
            throw CaptureError.session("Use --format 1280x720 or 1920x1080 with an optional :index.")
        }
        if parts.count == 2 {
            guard let index = Int(parts[1]), index >= 0, String(index) == parts[1] else {
                throw CaptureError.session("Invalid device format index.")
            }
            mode = CaptureMode(size: size, index: index)
        } else {
            mode = CaptureMode(size: size)
        }
    }

    static func surveyDevices() -> [CameraChoice] {
        do {
            let request = try CaptureRequest(arguments: CommandLine.arguments)
            let choices = request.devices()
            return try request.cameraID == nil ? choices : [request.camera(in: choices)]
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(2)
        }
    }

    func devices() -> [CameraChoice] {
        CameraCapture.cameras(builtInOnly: cameraID == "built-in")
    }

    func camera(in choices: [CameraChoice]) throws -> CameraChoice {
        guard
            let camera = choices.first(where: {
                cameraID == "built-in" ? $0.builtIn : cameraID == nil || $0.id == cameraID
            }),
            camera.id != VirtualCamera.deviceID.uuidString
        else { throw CaptureError.cameraNotFound }
        return camera
    }
}
