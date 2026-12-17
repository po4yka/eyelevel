import CoreMedia
import Foundation
import os

/// Exercise independent writers on one simulated clock. The offsets are known in advance.
enum SyntheticRig {
    static func write(to directory: URL) throws {
        let group = try StreamGroup(directory: directory)
        let failure = OSAllocatedUnfairLock<String?>(initialState: nil)
        DispatchQueue.concurrentPerform(iterations: StreamGroup.names.count) { stream in
            do {
                let pool = try LocalBuffers(size: .hd)
                for index in 0..<16 {
                    try autoreleasepool {
                        let buffer = try pool.take()
                        let flash = (2...4).contains(index) || (11...13).contains(index)
                        let ticks = index * (2000 + stream) + stream * 60
                        try SyntheticSource.paint(buffer, token: UInt32(ticks), flash: flash)
                        let time = CMTime(value: Int64(ticks), timescale: 60000)
                        let sample = try LocalBuffers.sample(buffer, at: time, duration: VirtualCamera.frameDuration)
                        try group.append(sample, stream: stream, at: time.seconds)
                    }
                }
            } catch {
                failure.withLock { if $0 == nil { $0 = error.localizedDescription } }
                group.abort()
            }
        }
        if let reason = failure.withLock({ $0 }) { throw RecorderError.incomplete(reason) }
        try group.close()
    }
}

extension SyntheticRig {
    /// Exercise the physical recording sink without a camera or a publication client.
    static func record(_ arguments: [String]) throws {
        guard arguments.count == 3, let seconds = Int(arguments[2]), (1...86400).contains(seconds) else {
            throw LocalFailure("Use --synthetic-record <new local directory> <whole seconds>.")
        }
        let directory = try RecordingLimits.directory(arguments[1])
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw LocalFailure("Select a new stream directory.")
        }
        try RecordingSpace.check(directory, required: RecordingSpace.required(size: .hd, seconds: Double(seconds)))
        let pool = try LocalBuffers(size: .hd)
        let window = RecordingWindow(start: hostSeconds(), seconds: Double(seconds))
        let sink = try RecordingSink(directory: directory, window: window)
        let started = Date().formatted(.iso8601)
        let start = hostSeconds()
        var deadline = start
        let period = VirtualCamera.frameDuration.seconds
        for index in 0..<(seconds * 30) {
            try autoreleasepool {
                let time = CMTime(value: Int64(index), timescale: 30)
                let buffer = try pool.take()
                try SyntheticSource.paint(buffer, token: UInt32(index))
                // Never deliver a burst to compensate for a late wake-up or buffer allocation.
                let delay = deadline - hostSeconds()
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                if let error = sink.error { throw error }
                let arrival = hostSeconds()
                deadline = max(deadline + period, arrival + period / 2)
                sink.enqueue(buffer, time: time, arrival: arrival, effects: [:])
            }
        }
        try sink.finish(
            status: .running, failure: nil, targetsSHA256: StreamEnd.noTargets,
            context: RecordingContext(
                selector: "synthetic", configuration: "synthetic 1280x720", hostClock: false,
                started: started, seconds: Double(seconds), synthetic: true))
        try report(sink, directory: directory, start: start, seconds: seconds)
    }

    private static func report(_ sink: RecordingSink, directory: URL, start: Double, seconds: Int) throws {
        let elapsed = hostSeconds() - start
        let report = try FrameStreamReader(directory: directory).verify()
        print("Generated frames \(report.frames), storage seconds \(elapsed), stored bytes \(sink.writer.storedBytes)")
        print(String(format: "Actual submission rate %.3f FPS", Double(report.frames) / elapsed))
        print("Peak reserved recording bytes \(sink.peakReservation)")
        print(report.captureReport)
        guard report.usable, report.frames == seconds * 30 else { throw LocalFailure("Synthetic capture failed.") }
        print("PASS")
    }
}
