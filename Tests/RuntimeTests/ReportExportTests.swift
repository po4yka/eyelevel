import AppKit
import Testing

@MainActor struct ReportExportTests {
    @Test func paginationAndFiles() async throws {
        var book = ReportBook("Test")
        book.add("Sessions", "Day", ["Session", "Frames"], (1...27).map { ["Session \($0)", String($0)] })
        #expect(book.pages.map { $0.rows.count } == [13, 13, 1])
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        for format in ReportBook.Format.allCases {
            let url = dir.appending(path: "report." + format.rawValue.lowercased())
            try Data("prior file".utf8).write(to: url)
            try await book.save(format, page: 2, to: url)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attrs[.posixPermissions] as? Int == 0o600)
            switch format {
            case .pdf:
                let document = try #require(CGPDFDocument(url as CFURL))
                #expect(document.numberOfPages == 3)
                #expect(document.page(at: 3)?.getBoxRect(.mediaBox).width == 960)
            case .png:
                let image = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
                #expect(image.pixelsWide == 1920 && image.pixelsHigh == 1360)
            case .csv:
                let text = try String(contentsOf: url, encoding: .utf8)
                #expect(text.contains("Session 1\"") && text.contains("Session 27\""))
                #expect(text.components(separatedBy: "\r\n").count == 29)
            }
        }
        await #expect(throws: CocoaError.self) { try await book.data(.png, page: 3) }
        await #expect(throws: (any Error).self) { try await book.save(.csv, page: 0, to: dir) }
    }

    @Test func rejectUnsafeDestinations() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let link = root.appending(path: "linked")
        try files.createSymbolicLink(at: link, withDestinationURL: root)
        let original = root.appending(path: "original.csv")
        let before = Data("prior file".utf8)
        try before.write(to: original)
        let alias = root.appending(path: "alias.csv")
        try files.createSymbolicLink(at: alias, withDestinationURL: original)
        var book = ReportBook("Test")
        book.add("Study", "Day", ["Session", "Frames"], [["A", "10"]])
        for folder in ["CloudStorage", "Mobile Documents", "OneDrive - Test"] {
            let dir = root.appending(path: folder)
            try files.createDirectory(at: dir, withIntermediateDirectories: false)
            await #expect(throws: (any Error).self) {
                try await book.save(.csv, page: 0, to: dir.appending(path: "report.csv"))
            }
            #expect(try files.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
        for url in [link.appending(path: "original.csv"), alias] {
            await #expect(throws: (any Error).self) { try await book.save(.csv, page: 0, to: url) }
        }
        #expect(try Data(contentsOf: original) == before)
        #expect(try files.destinationOfSymbolicLink(atPath: alias.path) == original.path)
        #expect(!RecordingLimits.isLocal(root, volume: URLResourceValues()))
    }

    @Test func recordingFailure() throws {
        let plan = try RecordingScenario.make(name: .pilot, seed: 1, split: "train", rounds: 1)
        let report = RecordingReport(
            version: 1, sessionID: UUID(), stream: "private/path", started: "2026-01-01",
            cameraKey: "private-key", scenario: plan, duration: 1, frames: 20, failed: 1, dropped: 0, gaps: 0,
            changes: 0, longestInterval: 0.05, presentationP95MS: nil,
            visits: [.init(sourceIndex: 0, outcome: .correct, correctAnswer: true, frames: 20, eligible: 10)])
        let book = ReportBook.recording(report)
        #expect(book.pages[0].heading.contains("failed"))
        #expect(book.pages[1].rows[0][3] == "0")
        #expect(book.pages.allSatisfy { !$0.detail.contains("private") })
    }

    @Test func safeCSV() async throws {
        var book = ReportBook("Тест")
        book.add("Study", "A, B", ["Area", "Difference"], [["  =1+1", "-2.5"], ["A\"B\nC", ""]])
        let data = try await book.data(.csv, page: 0)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"Тест\",\"1\",\"Study\",\"A, B\",\"'  =1+1\",\"Difference\",\"-2.5\""))
        #expect(text.contains("\"A\"\"B\nC\",\"Difference\",\"\"\r\n"))
    }

    @Test func selectedFramesAndAreas() async throws {
        let point = CGPoint(x: 0.25, y: 0.75)
        let frames = (0...4).map { i in
            GazeTrace.Sample(time: Double(i) * 0.04, reset: i == 3, right: i == 3 ? nil : point, left: nil)
        }
        let slice = frames[1...3]
        let plot = GazePlot(trace: GazeTrace(slice, eye: .right), eye: .right, mode: .both, radius: 0.025, aspect: 2)
        let area = GazeArea(name: "Left", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        let book = ReportBook.map(plot, session: "Session", samples: slice, events: [], areas: [area])
        let data = try await book.data(.csv, page: 0)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains(",1,0.04,0.25,0.75,false"))
        #expect(text.contains(",3,0.12,,,true"))
        #expect(text.components(separatedBy: "\"Trace\"").count == 4)
        #expect(text.contains("\"1 · Left\",\"Share (%)\",\"100.0\""))
        #expect(book.pages.count == 3)
        let image = try await book.data(.png, page: 0)
        #expect(NSBitmapImageRep(data: image) != nil)
    }

    @Test func unobservedAreas() async throws {
        let area = GazeArea(name: "Left", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        let samples = [0.0, 0.08].map {
            GazeTrace.Sample(time: $0, reset: false, right: CGPoint(x: 0.75, y: 0.5), left: nil)
        }
        let source = AreaStudy.Input(
            session: "A", day: "2026-01-01", scenario: "grid", fit: "fit", samples: samples, events: [])
        for eye in [GazeTrace.Eye.left, .right] {
            let study = try await AreaStudy.analyze([source], areas: [area], display: [800, 600], eye: eye, bins: 5)
            let book = ReportBook.comparison(study, first: 0, second: 0, area: 0, metric: .share)
            let summary = try #require(book.pages.first { $0.heading == "Gaze distribution" })
            let bins = try #require(book.pages.first { $0.heading.hasPrefix("Time course") })
            let csv = try await book.data(.csv, page: 0)
            let text = try #require(String(data: csv, encoding: .utf8))
            if eye == .left {
                #expect(summary.rows.allSatisfy { $0.dropFirst().allSatisfy(\.isEmpty) })
                #expect(bins.rows.allSatisfy { $0[3] == "0.0" && $0[4].isEmpty && $0[5].isEmpty })
                #expect(text.contains(#""1 · Left","Visits","""#))
            } else {
                #expect(summary.rows[0] == ["1 · Left", "0.0", "0.0", "0", "", "0", "0.0"])
                #expect(bins.rows.allSatisfy { $0[4] == "0.0" && $0[5] == "0.0" })
                #expect(text.contains(#""1 · Left","Visits","0""#))
            }
        }
    }

    @Test func comparison() async throws {
        let areas = [GazeArea(name: "Left", bounds: CGRect(x: 0, y: 0, width: 0.5, height: 1))]
        let inputs = [0.25, 0.75].map { x in
            let samples = [0.0, 0.08].map { time in
                GazeTrace.Sample(time: time, reset: false, right: CGPoint(x: x, y: 0.5), left: nil)
            }
            return AreaStudy.Input(
                session: String(x), day: "2026-01-01", scenario: "grid", fit: "fit", samples: samples, events: [])
        }
        let study = try await AreaStudy.analyze(inputs, areas: areas, display: [1000, 500], eye: .right, bins: 5)
        let book = ReportBook.comparison(study, first: 0, second: 1, area: 0, metric: .share)
        #expect(book.pages.first?.rows.first?.last == "-100.0")
        let data = try await book.data(.csv, page: 1)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("Time course · 1 · Left"))
        #expect(!text.contains("time_s"))
    }
}
