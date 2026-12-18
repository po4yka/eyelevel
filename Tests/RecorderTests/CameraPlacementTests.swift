import Foundation
import Testing

struct CameraPlacementTests {
    @Test func presetsAndCoordinates() throws {
        let all = CameraPlacement.Preset.allCases
        #expect(all.count == 11)
        for preset in all {
            let pose = try #require(preset.placement(at: 600))
            #expect(pose.source == .planned)
            #expect(pose.centered == (preset == .front))
            #expect(pose.z == 0 && pose.roll == 0)
            #expect(abs(atan2(-pose.x, 600) * 180 / .pi - pose.yaw) < 0.06)
            #expect(abs(atan2(-pose.y, hypot(600, pose.x)) * 180 / .pi - pose.pitch) < 0.06)
            #expect(CameraPlacement(argument: pose.argument) == pose)
        }
        #expect(CameraPlacement.Preset.left.placement(at: 600)?.x == -161)
        #expect(CameraPlacement.Preset.farRight.placement(at: 600)?.x == 346)
        #expect(CameraPlacement.Preset.above.placement(at: -10) == nil)
        let measured = try #require(CameraPlacement(argument: "measured,-300,400,100,15,-15,5"))
        #expect(measured.rangeMM(eyeDistance: 1300) == 1300)
        #expect(measured.rangeMM(eyeDistance: 100) == nil)
    }

    @Test func validatePlacement() throws {
        for invalid in [
            "manual,1,2,3,4,5,6", "planned,1,2,,3,4,5,6", "planned,nan,0,0,0,0,0",
            "measured,5001,0,0,0,0,0", "planned,0,0,0,90,0,0", "planned,0,0,0,0,-90,0", "planned,0,0,0,0,0,181",
        ] {
            #expect(CameraPlacement(argument: invalid) == nil)
        }
        var context = RecordingContext(selector: "test", configuration: "", hostClock: true, started: "", seconds: 60)
        let args = ["--camera-placement", "planned,1,2,3,4,5,6"]
        #expect(throws: RecorderError.self) { try context.configure(args) }
        #expect(throws: RecorderError.self) { try context.configure(["--camera-position", "side"] + args + args) }
        try context.configure(["--camera-position", "side"] + args)
        #expect(context.placement?.pitch == 5 && context.screenCornersMM == nil)
        var setup = RecordingSetup(plan: SessionPlan(), cameraID: "test", format: "1280x720:1")
        setup.position = "front"
        let key = PositionGuide.Setup(setup)
        setup.placement = context.placement
        #expect(setup.guidePosition == "angled" && key != PositionGuide.Setup(setup))
    }

    @Test func savedPlacements() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let key = CameraModeKey.key("private selector")
        let pose = try #require(CameraPlacement.Preset.upperRight.placement(at: 600))
        let library = PlacementLibrary(entries: [.init(camera: key, label: "Right", placement: pose)])
        try library.save(root, replacing: .init())
        #expect(try PlacementLibrary.load(root) == library)
        #expect(throws: RecorderError.self) { try library.save(root, replacing: .init()) }
        let file = root.appendingPathComponent("placements.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("private selector"))
        try PlacementLibrary().save(root, replacing: library)
        #expect(try PlacementLibrary.load(root).entries.isEmpty)
        try FileManager.default.removeItem(at: file)
        let outside = root.deletingLastPathComponent().appendingPathComponent("other")
        try Data(text.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(throws: RecorderError.self) { try PlacementLibrary.load(root) }
    }
}
