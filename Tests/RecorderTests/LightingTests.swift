import AppKit
import SwiftUI
import Testing

struct LightingTests {
    private let face = CGRect(x: 32, y: 16, width: 64, height: 40)

    private func image(_ level: CGFloat, directional: Bool = false) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(
            CGContext(
                data: nil, width: 128, height: 72, bitsPerComponent: 8,
                bytesPerRow: 512, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(red: level, green: level, blue: level, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 128, height: 72))
        if directional {
            bitmap.setFillColor(red: 0.25, green: 0, blue: 0, alpha: 1)
            bitmap.fill(face)
            bitmap.setFillColor(red: 0.75, green: 0.75, blue: 0.75, alpha: 1)
            bitmap.fill(CGRect(x: 32, y: 36, width: 32, height: 20))
        }
        return try #require(bitmap.makeImage())
    }

    @Test func regionsAndEyes() throws {
        let left = EyeSignal(IrisPatch(pixels: Array(repeating: 255, count: 6144), opening: 1))
        let right = EyeSignal(IrisPatch(pixels: Array(repeating: 40, count: 6144), opening: 1))
        let source = try image(1, directional: true)
        let light = try #require(LightingSample(source, face: face, left: left, right: right))
        #expect(light.cues == [.leftLight, .overhead, .backlight, .glare, .uneven])
        #expect(light.values[.eyeDifference] == 215)
        #expect(light.values[.leftBright] == 1 && light.values[.rightBright] == 0)
        #expect((light.values[.redMinusBlue] ?? 0) > 0)
        #expect((light.values[.background] ?? 0) > 254)
        let full = try #require(LightingSample(source, face: CGRect(x: 0, y: 0, width: 128, height: 72)))
        #expect(full.values[.background] == nil && !full.cues.contains(.backlight))
        let tiny = try #require(LightingSample(source, face: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(tiny.values[.face] == nil && tiny.values[.left] == nil)
    }

    @Test func repeatedSwings() throws {
        var history = LightingHistory()
        let dark = try #require(LightingSample(try image(0)))
        let bright = try #require(LightingSample(try image(1)))
        #expect(dark.values[.shadows] == 1 && dark.cues == [.dark])
        #expect(bright.values[.highlights] == 1 && bright.cues == [.bright])
        for (index, reading) in [dark, dark, bright, bright, dark, bright].enumerated() {
            var sample = reading
            history.observe(&sample, at: Double(index) * 0.5)
            #expect(sample.cues.contains(.unstable) == (index == 5))
        }
        var afterGap = dark
        history.observe(&afterGap, at: 6)
        #expect(afterGap.values[.variation] == nil && !afterGap.cues.contains(.unstable))
    }

    private func report(_ split: String = "train") throws -> RecordingReport {
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: split, rounds: 1)
        return RecordingReport(
            version: 1, sessionID: UUID(), stream: "time/camera", started: "start",
            cameraKey: "key", scenario: plan, duration: 1, frames: 31, failed: 0, dropped: 0, gaps: 0,
            changes: 0, longestInterval: 0.034, presentationP95MS: nil, visits: [])
    }

    private func summary() throws -> LightingReport {
        var data = LightingReport()
        data.add(try LightingSample(image(0)), stream: "time/camera")
        data.add(nil, stream: "time/camera")
        data.add(try LightingSample(image(1, directional: true), face: face), stream: "time/camera")
        return data
    }

    @Test func sessionBinding() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try summary()
        let session = try report()
        #expect(throws: (any Error).self) { try data.save(for: report("test"), in: folder) }
        try data.save(for: session, in: folder)
        let saved = try LightingReport.read(for: session, in: folder)
        #expect(saved.attempts == 3 && saved[.scene]?.count == 2 && saved[.face]?.count == 1)
        #expect(saved[.left] == nil && saved.count(.backlight) == 1)
        #expect(throws: (any Error).self) { try data.save(for: session, in: folder) }
        #expect(throws: (any Error).self) { try LightingReport.read(for: report(), in: folder) }
        try Data("{}".utf8).write(to: folder.appendingPathComponent(LightingReport.filename))
        #expect(throws: (any Error).self) { try LightingReport.read(for: session, in: folder) }
    }

    @Test @MainActor func renderLighting() throws {
        let data = try summary()
        for width in [420, 820] {
            let content = VStack(alignment: .leading) {
                LightingView(report: data)
                LightingDetails(data: data, preview: false)
            }.padding().frame(width: CGFloat(width)).background(Color(nsColor: .windowBackgroundColor))
            let image = try #require(ImageRenderer(content: content).cgImage)
            #expect(image.width == width && image.height > 150)
        }
    }
}
