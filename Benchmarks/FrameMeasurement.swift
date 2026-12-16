import CoreMedia
import Foundation

/// The times of one published frame, in seconds of the host clock.
struct PublishedFrame {
    let timestamp: CMTime
    /// The capture callback received the frame.
    let arrival: Double
    /// The GPU wrote the output buffer.
    let prepared: Double
    /// The sink accepted the frame.
    let enqueued: Double
    let gpuSeconds: Double
    /// The proxy calls of the frame, when the proxies are in the frame path.
    let proxy: ProxyTimes?
}

struct FrameMeasurement {
    private var published: [CMTime: PublishedFrame] = [:]
    private var receipts = ClientReceipts<CMTime>()
    private var publications: [CMTime: Double] = [:]
    private var invalid = false

    mutating func publish(_ frame: PublishedFrame) {
        guard frame.timestamp.isNumeric, published[frame.timestamp] == nil,
            frame.timestamp.seconds <= frame.arrival, frame.arrival <= frame.prepared,
            frame.prepared <= frame.enqueued, frame.enqueued.isFinite
        else {
            invalid = true
            return
        }
        published[frame.timestamp] = frame
    }

    mutating func receive(_ timestamp: CMTime, at time: Double, publication: Double? = nil) {
        guard timestamp.isNumeric, time.isFinite else {
            invalid = true
            return
        }
        if let publication, receipts.first[timestamp] == nil {
            guard publication.isFinite, publication <= time, publication >= timestamp.seconds else {
                invalid = true
                return
            }
            publications[timestamp] = publication
        }
        receipts.record(timestamp, at: time)
    }

    func report(start: Double, end: Double, window: Double) -> MeasurementReport {
        let received = receipts.first
        guard !invalid, publications.allSatisfy({ (published[$0.key]?.prepared ?? 0) <= $0.value }),
            published.allSatisfy({ $0.value.enqueued <= (received[$0.key] ?? .infinity) })
        else {
            return MeasurementReport(
                text: "FAIL: invalid or duplicate publication timestamp or inconsistent stage order", valid: false)
        }
        return summarize(received: received, start: start, end: end, window: window)
    }

    private func summarize(received: [CMTime: Double], start: Double, end: Double, window: Double) -> MeasurementReport
    {
        let frames = published.filter { $0.value.arrival >= start && $0.value.arrival < end }
        let matched = frames.compactMap { key, frame in received[key].map { (frame, $0) } }
        let client = ClientWindow(published: published, received: received, interval: start..<end, window: window)
        let gap = String(format: "%.1f ms", client.gap * 1000)
        let text = [
            "frames: published by the host \(frames.count), received by the client with the same timestamp \(matched.count), client frames with an unknown timestamp \(client.unknown), repeated client frames in the complete run \(receipts.repeated)",
            "new client frames in each \(Int(window)) s window: \(client.counts), longest gap between new client frames or an edge of the window: \(gap)",
            // The footprint of the process includes these records.
            "records of the measurement in the complete run: \(published.count) published frames, \(received.count) client frames",
            captureStart(start),
            "stage, ms: p50 / p95 / p99 / max",
            line("capture timestamp to capture callback", frames.values.map { $0.arrival - $0.timestamp.seconds }),
            line(
                "frame preparation: capture callback to finished output buffer",
                frames.values.map { $0.prepared - $0.arrival }),
            line("  of that, GPU", frames.values.map(\.gpuSeconds)),
            line("  of that, proxy estimator call", frames.values.compactMap(\.proxy?.estimator)),
            line("  of that, proxy generator call", frames.values.compactMap(\.proxy?.generator)),
            line("  of that, proxy validation", frames.values.compactMap(\.proxy?.validation)),
            line("  of that, copies between textures and tensors", frames.values.compactMap(\.proxy?.copies)),
            line(
                "sink: finished output buffer to accepted by the sink", frames.values.map { $0.enqueued - $0.prepared }),
            line("capture timestamp to accepted by the sink", frames.values.map { $0.enqueued - $0.timestamp.seconds }),
            publicationReport(matched),
            line("transport: accepted by the sink to client callback", matched.map { $1 - $0.enqueued }),
            line("complete: capture callback to client callback", matched.map { $1 - $0.arrival }),
            line(
                "frame age at the client: capture timestamp to client callback",
                matched.map { $1 - $0.timestamp.seconds }),
            "published frames that did not reach the client: \(frames.count - matched.count)",
            // The join by timestamp is valid only when the client shows no frame that the host did not publish.
            client.valid
                ? "PASS: each client frame has the timestamp of a published frame"
                : "FAIL: the client frames do not agree with the published frames",
        ].joined(separator: "\n")
        return MeasurementReport(text: text, valid: client.valid)
    }

    private func captureStart(_ start: Double) -> String {
        guard let first = published.values.min(by: { $0.arrival < $1.arrival }), first.arrival < start else {
            return "no published frame before the window"
        }
        let startup = published.values.filter { $0.arrival < start }
        let delay = (first.arrival - first.timestamp.seconds) * 1000
        return String(format: "first published capture to callback %.2f ms", delay)
            + "\n"
            + line(
                "warm-up capture to callback (ms p50/p95/p99/max)", startup.map { $0.arrival - $0.timestamp.seconds })
    }

    private func publicationReport(_ matched: [(PublishedFrame, Double)]) -> String {
        let samples = matched.compactMap { frame, receipt in
            publications[frame.timestamp].map { (frame, $0, receipt) }
        }
        guard samples.count == matched.count, !samples.isEmpty else {
            return "extension publication unavailable: \(samples.count) stamps for \(matched.count) matched frames"
        }
        return [
            line("capture to extension publication (matched frames)", samples.map { $0.1 - $0.0.timestamp.seconds }),
            line("prepared to extension publication", samples.map { $0.1 - $0.0.prepared }),
            line("extension publication to client", samples.map { $0.2 - $0.1 }),
        ].joined(separator: "\n")
    }

    private func line(_ name: String, _ seconds: [Double]) -> String {
        guard let p50 = FrameStatistics.percentile(seconds, 0.5), let p95 = FrameStatistics.percentile(seconds, 0.95),
            let p99 = FrameStatistics.percentile(seconds, 0.99), let max = seconds.max()
        else { return "\(name): no frames" }
        return String(format: "%@: %.2f / %.2f / %.2f / %.2f", name, p50 * 1000, p95 * 1000, p99 * 1000, max * 1000)
    }
}
