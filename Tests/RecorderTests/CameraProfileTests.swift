import Foundation
import Testing

struct CameraProfileTests {
    @Test func cameraModeBinding() async throws {
        let mode = CameraModeKey(
            cameraKey: CameraModeKey.key("camera"), configuration: "mode",
            width: 640, height: 480, pixelFormat: 875_704_438, effects: [:], zoom: "fixed")
        let key = try #require(String(data: JSONEncoder().encode(mode), encoding: .utf8))
        let profile = """
            {"version":1,"mode":\(key),"source":"checkerboard","width":640,"height":480,
             "sessionID":"\(UUID().uuidString)","indexSHA256":"\(String(repeating: "a", count: 64))",
             "fx":500,"fy":510,"cx":320,"cy":240,"k1":-0.05,"k2":0,"k3":0,"p1":0,"p2":0,
             "rms":0.1,"heldOutRMS":0.2,"viewRMS":[0.1,0.1,0.1,0.1,0.2,0.2],"maxRMS":0.5}
            """
        try LensProfile.check(profile, mode: mode)
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = directory.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let file = data.appendingPathComponent("lens.json")
        try Data(profile.utf8).write(to: file)
        var context = RecordingContext(
            selector: "camera", configuration: "mode", hostClock: true,
            started: Date().formatted(.iso8601), seconds: 1)
        try context.configure(["--camera-profile", file.path, "--zoom-setting", "fixed"])
        #expect(context.profile == profile)
        try await checkPreviewBinding(file, profile: profile)
        for bad in ["z", "A", "é"] {
            let changed = profile.replacingOccurrences(
                of: String(repeating: "a", count: 64),
                with: String(repeating: bad, count: 64))
            #expect(throws: RecorderError.self) { try LensProfile.check(changed, mode: mode) }
        }
        for bad in ["fixed", "mode", "cameraKey"] {
            let changed = profile.replacingOccurrences(of: "\"\(bad)\"", with: "\"wrong\"")
            #expect(throws: (any Error).self) { try LensProfile.check(changed, mode: mode) }
        }
        #expect(throws: RecorderError.self) {
            try LensProfile.check(profile.replacingOccurrences(of: "0.5}", with: "0.15}"), mode: mode)
        }
    }

    private func checkPreviewBinding(_ file: URL, profile: String) async throws {
        let root = file.deletingLastPathComponent()
        let setup = RecordingSetup(
            plan: SessionPlan(name: .pilot), cameraID: "camera", format: "1280x720:3",
            root: root, customSeconds: "10", zoom: "fixed", profile: file)
        let (prepared, preview) = try await setup.preparePreview()
        let args = prepared.launch(folder: root, day: GuidedCatalog.today)
        #expect(preview.profile == profile)
        #expect(try LensProfile.read(args) == profile)
        let other = profile.replacingOccurrences(of: "\"fx\":500", with: "\"fx\":505")
        try Data(other.utf8).write(to: file)
        #expect(try setup.validate().profile == other)
        #expect(throws: RecorderError.self) { try prepared.prepareFolder() }
        #expect(throws: RecorderError.self) { try LensProfile.read(args) }
        var child = preview
        #expect(throws: RecorderError.self) { try child.configure(args) }
    }

    @Test func measuredScreen() throws {
        try CameraMetadata.validateScreen([210, 5, 0, -210, 5, 0, 210, 255, 0])
        #expect(throws: RecorderError.self) { try CameraMetadata.validateScreen(Array(repeating: 0, count: 9)) }
    }
}

extension CameraProfileTests {
    @Test func screenLighting() {
        func mode(_ effects: [String: Bool]) -> CameraModeKey {
            CameraModeKey(
                cameraKey: "camera", configuration: "mode", width: 640, height: 480,
                pixelFormat: 875_704_438, effects: effects, zoom: "fixed")
        }
        let off = mode(["edgeLight": false])
        let on = mode(["edgeLight": true])
        #expect(off != on)
        #expect(off.matchesLens(on))
        #expect(!off.matchesLens(mode(["portrait": true])))
    }
}
