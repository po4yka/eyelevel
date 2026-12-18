import SwiftUI
import UniformTypeIdentifiers

@MainActor struct ReportBook: Identifiable {
    enum Format: String, CaseIterable {
        case pdf = "PDF"
        case csv = "CSV"
        case png = "PNG"
        var type: UTType {
            switch self {
            case .pdf: .pdf
            case .csv: .commaSeparatedText
            case .png: .png
            }
        }
    }

    struct Page {
        let heading, detail: String
        let headers: [String]
        let rows: [[String]]
        let figure: AnyView?
    }

    struct Track {
        let eye: GazeTrace.Eye
        let samples: ArraySlice<GazeTrace.Sample>
    }

    var track: Track?
    let id = UUID()
    let title: String
    private(set) var pages = [Page]()

    init(_ title: String) { self.title = title }

    mutating func add(
        _ heading: String, _ detail: String, _ headers: [String], _ rows: [[String]], figure: AnyView? = nil
    ) {
        let limit = figure == nil ? 13 : 4
        for start in stride(from: 0, to: max(1, rows.count), by: limit) {
            pages.append(
                Page(
                    heading: heading, detail: detail, headers: headers,
                    rows: Array(rows.dropFirst(start).prefix(limit)), figure: figure))
        }
    }

    static func number(_ value: Double?) -> String { value.map { String($0) } ?? "" }

    private static func field(_ text: String) -> String {
        var safe = text
        if let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first,
            "=+-@".contains(first), Double(text)?.isFinite != true
        {
            safe = "'" + text
        }
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func csv() async throws -> Data {
        var output =
            "report,page,section,context,item,metric,value" + (track == nil ? "" : ",frame,time_s,x,y,reset") + "\r\n"
        let suffix = track == nil ? "\r\n" : ",,,,,\r\n"
        for (index, page) in pages.enumerated() {
            if index.isMultiple(of: 16) {
                await Task.yield()
                try Task.checkCancellation()
            }
            let prefix = [title, String(index + 1), page.heading, page.detail].map(Self.field).joined(separator: ",")
            for row in page.rows {
                let key = prefix + "," + Self.field(row.first ?? "")
                for (metric, value) in zip(page.headers.dropFirst(), row.dropFirst()) {
                    output += key + "," + Self.field(metric) + "," + Self.field(value) + suffix
                }
            }
        }
        if let track {
            let prefix = [title, "1", "Trace", track.eye.rawValue, "", "", ""].map(Self.field).joined(separator: ",")
            for i in track.samples.indices {
                if i.isMultiple(of: 1024) {
                    await Task.yield()
                    try Task.checkCancellation()
                }
                let sample = track.samples[i]
                let point = sample.position(track.eye)
                let x = Self.number(point.map { Double($0.x) })
                let y = Self.number(point.map { Double($0.y) })
                output += prefix + ",\(i),\(sample.time),\(x),\(y),\(sample.reset)\r\n"
            }
        }
        return Data(output.utf8)
    }

    func view(_ index: Int) -> some View {
        ReportPage(book: self, index: index).environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
    }

    func data(_ format: Format, page: Int) async throws -> Data {
        guard pages.indices.contains(page) else { throw CocoaError(.fileWriteUnknown) }
        switch format {
        case .csv: return try await csv()
        case .png:
            let renderer = ImageRenderer(content: view(page))
            renderer.scale = 2
            guard let image = renderer.cgImage,
                let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            return data
        case .pdf:
            let buffer = NSMutableData()
            var bounds = CGRect(x: 0, y: 0, width: 960, height: 680)
            guard let consumer = CGDataConsumer(data: buffer),
                let context = CGContext(consumer: consumer, mediaBox: &bounds, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            for index in pages.indices {
                await Task.yield()
                if Task.isCancelled {
                    context.closePDF()
                    throw CancellationError()
                }
                autoreleasepool {
                    context.beginPDFPage(nil)
                    ImageRenderer(content: view(index)).render(rasterizationScale: 2) { _, draw in draw(context) }
                    context.endPDFPage()
                }
            }
            return try Self.finish(context, buffer: buffer, pages: pages.count)
        }
    }

    func save(_ format: Format, page: Int, to url: URL) async throws {
        let bytes = try await data(format, page: page)
        try Task.checkCancellation()
        try await Self.write(bytes, to: url)
    }

    private struct UnsafeDestination: LocalizedError {
        var errorDescription: String? { "Choose a local file outside cloud storage without symbolic links." }
    }

    nonisolated private static func checkDestination(_ url: URL) throws {
        let parent = url.deletingLastPathComponent()
        guard url.isFileURL, parent.resolvingSymlinksInPath().path == parent.path,
            (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil
        else { throw UnsafeDestination() }
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .isUbiquitousItemKey]
        guard RecordingLimits.isLocal(parent, volume: try parent.resourceValues(forKeys: keys)) else {
            throw UnsafeDestination()
        }
        if FileManager.default.fileExists(atPath: url.path) {
            guard RecordingLimits.isLocal(url, volume: try url.resourceValues(forKeys: keys)) else {
                throw UnsafeDestination()
            }
        }
    }

    @concurrent private static func write(_ bytes: Data, to url: URL) async throws {
        try checkDestination(url)
        let files = FileManager.default
        let directory = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: directory) }
        let temporary = directory.appending(path: "report")
        try bytes.write(to: temporary, options: .withoutOverwriting)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try Task.checkCancellation()
        try checkDestination(url)
        guard rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func finish(_ context: CGContext, buffer: NSMutableData, pages: Int) throws -> Data {
        context.closePDF()
        let data = buffer as Data
        guard let provider = CGDataProvider(data: data as CFData), CGPDFDocument(provider)?.numberOfPages == pages
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}
