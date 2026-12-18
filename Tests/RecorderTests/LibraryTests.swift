import Foundation
import Testing

@Suite("Local session library")
struct LibraryTests {
    @Test func filters() {
        let root = URL(fileURLWithPath: "/data/gaze")
        let first = LibrarySession(
            id: root.appendingPathComponent("one"), started: "2026-12-17", split: "train",
            scenario: "grid", camera: "ABC", lighting: "Daylight", status: .complete,
            frames: 90, missing: 0, bytes: 400, problem: nil)
        let second = LibrarySession(
            id: root.appendingPathComponent("two"), started: "2026-12-15", split: "validation",
            scenario: "head", camera: "DEF", lighting: "Desk lamp", status: .partial,
            frames: 30, missing: 1, bytes: 100, problem: nil)
        let rows = [first, second]
        var filter = LibrarySession.Filter(oldestFirst: true)
        #expect(filter.apply(rows).map(\.id) == [second.id, first.id])
        filter.text = "LAMP 12-15 def"
        #expect(filter.apply(rows).map(\.id) == [second.id])
        filter.split = "train"
        #expect(filter.apply(rows).isEmpty)
        filter = .init(split: "train", scenario: "grid", camera: "ABC", status: "Complete")
        #expect(filter.apply(rows).map(\.id) == [first.id])
        filter.status = "No report"
        #expect(filter.apply(rows).isEmpty)
    }

    @Test func conflictingPublication() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["train", "evaluator"].map { root.appendingPathComponent($0) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try GuidedCatalog.check(root, day: GuidedCatalog.today, split: folder.lastPathComponent)
        }
        func publish(_ folder: URL) throws {
            let entry = GuidedCatalog.Entry(
                path: "session/cam", day: GuidedCatalog.today,
                split: folder.lastPathComponent, intent: "pilot", fps: 30, cameraKey: "test",
                mode: "hd", plannedTargets: 9)
            try GuidedCatalog.write(entry, folder: folder)
        }
        try publish(folders[0])
        #expect(throws: RecorderError.self) { try publish(folders[1]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folders[1].path).isEmpty)
    }

    @Test func folderBoundary() throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = temp.appendingPathComponent("data")
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(try LibrarySession.scan(root).isEmpty)
        let base = root.appendingPathComponent("gaze")
        try manager.createDirectory(at: base, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: base.appendingPathComponent("alias"), withDestinationURL: temp)
        #expect(try LibrarySession.scan(root).isEmpty)
        let folder = base.appendingPathComponent("escape")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let entry = GuidedCatalog.Entry(
            path: "../outside", day: GuidedCatalog.today, split: "train", intent: "pilot",
            fps: 30, cameraKey: "test", mode: "hd", plannedTargets: 9)
        try GuidedCatalog.write(entry, folder: folder)
        #expect(throws: RecorderError.self) { try SessionDetail.load(folder) }
        #expect(try LibrarySession.scan(root).map(\.status) == [.invalid])
        #expect(throws: RecorderError.self) { try LibrarySession.scan(temp) }
    }
}
