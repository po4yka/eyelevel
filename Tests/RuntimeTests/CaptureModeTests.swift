import CoreMedia
import CoreVideo
import Foundation
import Testing

struct CaptureModeTests {
    @Test("Resolve a camera by identifier and a format by the original device index")
    func selection() throws {
        let cameras = [
            CameraChoice(id: "a", name: "USB", builtIn: false), CameraChoice(id: "b", name: "USB", builtIn: false),
        ]
        let formats: [CaptureSize?] = [nil, .fullHD, .hd, .fullHD]
        let request = try CaptureRequest(arguments: ["--camera", "b", "--format", "1920x1080:3"])
        #expect(try request.camera(in: cameras) == cameras[1])
        #expect(try request.mode.select(from: formats) == 3)
        #expect(throws: CaptureError.self) { try request.camera(in: [cameras[0]]) }
        #expect(throws: CaptureError.self) { try request.mode.select(from: [.fullHD]) }
        #expect(throws: CaptureError.self) { try request.mode.select(from: [nil, nil, nil, .hd]) }
        let standard = try CaptureRequest(arguments: [])
        #expect(try standard.camera(in: cameras) == cameras[0])
        #expect(try standard.mode.select(from: formats) == 2)
        #expect(throws: CaptureError.self) { try standard.mode.select(from: [nil, .fullHD]) }
        #expect(throws: CaptureError.self) {
            try standard.camera(in: [
                CameraChoice(id: VirtualCamera.deviceID.uuidString, name: "Eyelevel", builtIn: false)
            ])
        }
    }

    @Test("The built-in selector never falls back to a different camera")
    func builtInOnly() throws {
        let request = try CaptureRequest(arguments: ["--camera", "built-in"])
        let external = CameraChoice(id: "built-in", name: "FaceTime HD Camera", builtIn: false)
        let internalCamera = CameraChoice(id: "internal", name: "FaceTime HD Camera", builtIn: true)
        #expect(try request.camera(in: [external, internalCamera]) == internalCamera)
        #expect(throws: CaptureError.self) { try request.camera(in: [external]) }
        #expect(throws: CaptureError.self) { try request.camera(in: []) }
    }

    @Test("A malformed selection cannot silently select the default camera or format")
    func invalid() {
        for args in [
            ["--camera=b"], ["--format=1920x1080"], ["--camera"], ["--camera", "--format"],
            ["--camera", "a", "--camera", "b"],
            ["--format", "640x480"], ["--format", "1920x1080:-1"], ["--format", "1280x720:"],
            ["--format", "1920x1080:1:2"], ["--format", "1920x1080", "--format", "1280x720"],
        ] {
            #expect(throws: CaptureError.self) { try CaptureRequest(arguments: args) }
        }
    }

    @Test("The recording keeps both full-size planes before publication scaling")
    func recording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let buffer = try #require(
            TestPattern.makeBuffer(
                format: VirtualCamera.pixelFormat,
                width: 1920, height: 1080, attributes: [:]))
        #expect(CaptureSize.fullHD.accepts(buffer))
        #expect(!CaptureSize.hd.accepts(buffer))
        let writer = try FrameStreamWriter(directory: directory)
        try writer.append(buffer, time: .zero, hostSeconds: 1, effects: [:])
        try writer.close()
        let report = try FrameStreamReader(directory: directory).verify { entry, _ in
            if let frame = entry.frame {
                #expect(frame.planes.map(\.rawLength) == [1920 * 1080, 1920 * 540])
            }
        }
        #expect(report.frames == 1 && report.failed == 0)
    }
}
